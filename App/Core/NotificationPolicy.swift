import Foundation

/// What a notification should look like once the policy has said yes.
struct NotificationDispatch: Equatable, Sendable {
    var priority: NotificationPrefs.Priority
    var sound: String
    /// True when this is a repeat of a state the user has not acted on.
    var isReminder: Bool
    /// 1 for the first banner, 2 for the first reminder, and so on.
    var attempt: Int
    /// The channels this event goes out on. The Dock badge and the menu-bar
    /// count are derived from state rather than sent, so they are not here.
    var channels: Set<NotificationChannel> = [.banner, .sound]
}

/// Why a notification was not sent. Surfaced in the settings pane's live
/// explanation, and asserted directly by the tests.
enum NotificationSuppression: String, Equatable, Sendable {
    case masterOff
    case eventOff
    case projectOff
    case quietHours
    case appActive
    case visibleSession
    case directedByUncoilAuto
    case alreadySent
    case reminderOff
    case reminderNotDue
    case reminderLimit
    /// The event is on, but every channel it could go out on is off.
    case noChannel

    var label: String {
        switch self {
        case .masterOff: String(localized: "Notifications off")
        case .eventOff: String(localized: "Notifications off for this event")
        case .projectOff: String(localized: "Notifications off for the project")
        case .quietHours: String(localized: "Quiet hours")
        case .appActive: String(localized: "Uncoil in the foreground")
        case .visibleSession: String(localized: "The session is already on screen")
        case .directedByUncoilAuto: String(localized: "Uncoil Auto is directing this agent")
        case .alreadySent: String(localized: "Already announced for this state")
        case .reminderOff: String(localized: "Reminders off")
        case .reminderNotDue: String(localized: "Not time to remind yet")
        case .reminderLimit: String(localized: "Reminder limit reached")
        case .noChannel: String(localized: "Banner, sound and Dock bounce are off for this event")
        }
    }
}

enum NotificationDecision: Equatable, Sendable {
    case send(NotificationDispatch)
    case skip(NotificationSuppression)

    var dispatch: NotificationDispatch? {
        if case .send(let dispatch) = self { return dispatch }
        return nil
    }

    var suppression: NotificationSuppression? {
        if case .skip(let reason) = self { return reason }
        return nil
    }
}

/// How many times a given (session, event) pair has already notified, and when.
struct NotificationAttempt: Equatable, Sendable {
    var count = 0
    var lastSentAt: Date?
}

/// Pure decision layer for every banner Uncoil posts.
///
/// Kept free of `UNUserNotificationCenter`, timers and stores so the rules —
/// dedup, reminders, quiet hours, delivery filters — are asserted directly in
/// the unit suite rather than inferred from what did or did not pop up.
enum NotificationPolicy {
    struct Context: Equatable, Sendable {
        var now: Date
        /// True when Uncoil is the frontmost application.
        var appIsActive = false
        /// Every session on screen — the main window's, a split pane's, a key
        /// pop-out's. The same answer the sidebar's "seen" uses.
        var visibleSessionIDs: Set<UUID> = []
        /// True when the reminder sweep is asking, rather than a fresh event.
        var isReminderPass = false
        /// True when the companion bridge runs and a device is paired. The
        /// Watch/iPhone channel counts as a way out only then; otherwise an
        /// event whose other channels are all off would read as "sent" to a
        /// device nobody has.
        var companionDelivering = false

        /// The session the user is currently looking at, if any.
        var visibleSessionID: UUID? { visibleSessionIDs.first }

        init(
            now: Date,
            appIsActive: Bool = false,
            visibleSessionID: UUID? = nil,
            visibleSessionIDs: Set<UUID> = [],
            isReminderPass: Bool = false,
            companionDelivering: Bool = false
        ) {
            self.now = now
            self.appIsActive = appIsActive
            self.visibleSessionIDs = visibleSessionIDs.union(visibleSessionID.map { [$0] } ?? [])
            self.isReminderPass = isReminderPass
            self.companionDelivering = companionDelivering
        }
    }

    /// The dedup / reminder ledger key for a session's event.
    static func key(sessionID: UUID, event: NotificationEvent) -> String {
        "\(sessionID.uuidString)-\(event.rawValue)"
    }

    static func decide(
        event: NotificationEvent,
        projectID: UUID?,
        sessionID: UUID?,
        prefs: NotificationPrefs,
        attempt: NotificationAttempt,
        context: Context,
        calendar: Calendar = .current
    ) -> NotificationDecision {
        guard prefs.enabled else { return .skip(.masterOff) }
        guard prefs.isEnabled(event, project: projectID) else { return .skip(.eventOff) }
        if let projectID, !prefs.isEnabled(project: projectID) { return .skip(.projectOff) }

        let priority = prefs.priority(for: event, project: projectID)

        // Repeat handling comes before the delivery filters: a state that is
        // still unanswered but not yet due should read as "not due", not as
        // "app was in the foreground at that instant".
        let isReminder = attempt.count > 0
        if isReminder {
            guard context.isReminderPass else { return .skip(.alreadySent) }
            guard prefs.remindsAbout(event) else { return .skip(.reminderOff) }
            let limit = prefs.reminders.maxCount
            if limit > 0, attempt.count > limit { return .skip(.reminderLimit) }
            guard let last = attempt.lastSentAt else { return .skip(.reminderNotDue) }
            guard context.now.timeIntervalSince(last) >= prefs.reminders.interval else {
                return .skip(.reminderNotDue)
            }
        }

        // Quiet hours let high-priority events through when the user allows it;
        // everything else waits for the window to close.
        if prefs.quietHours.contains(context.now, calendar: calendar) {
            let exempt = prefs.quietHours.allowHighPriority && priority == .high
            if !exempt { return .skip(.quietHours) }
        }

        if prefs.onlyWhenBackgrounded, context.appIsActive { return .skip(.appActive) }
        if prefs.suppressForVisibleSession,
           let sessionID,
           context.visibleSessionIDs.contains(sessionID),
           context.appIsActive {
            return .skip(.visibleSession)
        }

        let channels = sendChannels(for: event, prefs: prefs, companionDelivering: context.companionDelivering)
        guard !channels.isEmpty else { return .skip(.noChannel) }
        return .send(NotificationDispatch(
            priority: priority,
            sound: channels.contains(.sound) ? prefs.sound(for: event, project: projectID) : "none",
            isReminder: isReminder,
            attempt: attempt.count + 1,
            channels: channels
        ))
    }

    /// The channels an event is sent on: banner, sound, Dock bounce, and the
    /// Watch/iPhone channel while a companion device can receive it.
    static func sendChannels(
        for event: NotificationEvent,
        prefs: NotificationPrefs,
        companionDelivering: Bool = false
    ) -> Set<NotificationChannel> {
        var candidates: [NotificationChannel] = [.banner, .sound, .dockBounce]
        if companionDelivering { candidates.append(.companion) }
        return Set(candidates.filter { prefs.isChannelOn($0, for: event) })
    }

    /// Whether an event may count towards a state-derived channel (Dock badge,
    /// menu-bar count). The badge obeys the master and event switches like a
    /// banner does; the menu-bar count is the monitor's own and obeys only its
    /// channel switch.
    static func counts(
        _ event: NotificationEvent,
        on channel: NotificationChannel,
        prefs: NotificationPrefs,
        projectID: UUID? = nil
    ) -> Bool {
        switch channel {
        case .menuBarCount:
            return prefs.isChannelOn(.menuBarCount, for: event)
        case .dockBadge, .banner, .sound, .dockBounce, .companion:
            guard prefs.enabled, prefs.isEnabled(event, project: projectID) else { return false }
            if let projectID, !prefs.isEnabled(project: projectID) { return false }
            return prefs.isChannelOn(channel, for: event)
        }
    }
}

/// The mutable side of the policy: who has been told what, and when.
///
/// Lives next to the pure rules rather than inside `SessionStore` so a reminder
/// sweep can be replayed in a test with an injected clock.
struct NotificationLedger: Equatable {
    private(set) var attempts: [String: NotificationAttempt] = [:]

    init() {}

    func attempt(sessionID: UUID, event: NotificationEvent) -> NotificationAttempt {
        attempts[NotificationPolicy.key(sessionID: sessionID, event: event)] ?? NotificationAttempt()
    }

    /// Records a delivered banner and returns nothing — callers already hold
    /// the dispatch they acted on.
    mutating func record(sessionID: UUID, event: NotificationEvent, at date: Date) {
        let key = NotificationPolicy.key(sessionID: sessionID, event: event)
        var value = attempts[key] ?? NotificationAttempt()
        value.count += 1
        value.lastSentAt = date
        attempts[key] = value
    }

    /// Clears one event's history — the state it described is over.
    mutating func clear(sessionID: UUID, event: NotificationEvent) {
        attempts.removeValue(forKey: NotificationPolicy.key(sessionID: sessionID, event: event))
    }

    /// Clears everything for a session (new turn, session ended).
    mutating func clear(sessionID: UUID) {
        let prefix = sessionID.uuidString
        attempts = attempts.filter { !$0.key.hasPrefix(prefix) }
    }

    /// Events currently mid-flight for a session, i.e. notified at least once
    /// and not yet cleared. This is what the reminder sweep walks.
    func pending() -> [(sessionID: UUID, event: NotificationEvent)] {
        attempts.keys.compactMap { key in
            // "<uuid>-<event>": the UUID's own dashes make a plain split unsafe,
            // so the event is taken from the tail and the rest is the id.
            guard let separator = key.lastIndex(of: "-") else { return nil }
            let rawEvent = String(key[key.index(after: separator)...])
            guard let event = NotificationEvent(rawValue: rawEvent),
                  let id = UUID(uuidString: String(key[key.startIndex..<separator]))
            else { return nil }
            return (id, event)
        }
    }
}
