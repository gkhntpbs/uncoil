import AppKit
import Foundation

/// Who has seen what: an occurrence counter per session and the occurrence the
/// user last acknowledged.
///
/// Every attention transition — entering a waiting state, an event worth a
/// notification — is a new occurrence. A session is acknowledged when the
/// acknowledged counter has caught up with it; the next occurrence marks it
/// again. In memory only: after a relaunch statuses are `.unknown` until the
/// daemon answers, so a restored wait counts as one fresh occurrence.
struct AttentionLedger: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var occurrence = 0
        var acknowledged = 0
        /// The trigger of the latest occurrence.
        var trigger: AttentionTrigger?
        /// An event nobody has seen yet, cleared with the acknowledgement.
        var unread: AttentionTrigger?
        var occurredAt: Date = .distantPast

        var isAcknowledged: Bool { acknowledged >= occurrence }
    }

    private(set) var entries: [UUID: Entry] = [:]

    init() {}

    func entry(_ id: UUID) -> Entry { entries[id] ?? Entry() }

    func isAcknowledged(_ id: UUID) -> Bool { entry(id).isAcknowledged }

    /// The unread trigger, while unacknowledged.
    func unread(_ id: UUID) -> AttentionTrigger? {
        let entry = entry(id)
        return entry.isAcknowledged ? nil : entry.unread
    }

    /// Records a new occurrence. `unread` marks it as an event rather than a
    /// state, so it stays after the state itself is gone.
    mutating func occur(_ id: UUID, trigger: AttentionTrigger, unread: Bool, at date: Date) {
        var entry = entry(id)
        let stillUnseen = entry.isAcknowledged ? nil : entry.unread
        entry.occurrence += 1
        entry.trigger = trigger
        entry.occurredAt = date
        if unread {
            // Of two unseen events, the more urgent one is what the row says.
            if let stillUnseen, stillUnseen.defaultPriority > trigger.defaultPriority {
                entry.unread = stillUnseen
            } else {
                entry.unread = trigger
            }
        }
        entries[id] = entry
    }

    /// Catches the acknowledgement up. Returns true when something changed.
    @discardableResult
    mutating func acknowledge(_ id: UUID) -> Bool {
        guard var entry = entries[id], !entry.isAcknowledged || entry.unread != nil else { return false }
        entry.acknowledged = entry.occurrence
        entry.unread = nil
        entries[id] = entry
        return true
    }

    mutating func forget(_ id: UUID) {
        entries.removeValue(forKey: id)
    }

    /// Sessions carrying an unseen event.
    var unreadSessions: Set<UUID> {
        Set(entries.compactMap { $0.value.isAcknowledged || $0.value.unread == nil ? nil : $0.key })
    }
}

/// A place a session can be on screen: the main window's detail, a split pane,
/// a pop-out window. Each surface reports what it shows.
struct AttentionViewer: Equatable, Sendable {
    var sessionID: UUID
    var since: Date
}

extension SessionStore {
    // MARK: - Reading

    func isAcknowledged(_ id: UUID) -> Bool { attentionLedger.isAcknowledged(id) }

    /// The resolved row appearance, before the animation budget.
    func attentionAppearance(
        for id: UUID,
        settings: AttentionSettings? = nil,
        environment: AttentionEnvironment = AttentionEnvironment()
    ) -> AttentionAppearance {
        AttentionResolver.resolve(
            status: status(of: id),
            acknowledged: attentionLedger.isAcknowledged(id),
            unread: attentionLedger.unread(id),
            directed: isDirectedByUncoilAuto(id),
            settings: settings ?? attentionSettings(),
            environment: environment
        )
    }

    /// Sessions on screen right now. Empty while Uncoil is not frontmost: a
    /// window behind another app is not being looked at. The notification
    /// policy's "visible session" reads the same answer.
    var visibleSessionIDs: Set<UUID> {
        guard appIsActive() else { return [] }
        return Set(attentionViewers.values.map(\.sessionID))
    }

    // MARK: - Viewing

    /// A surface started showing a session.
    func beginViewing(_ id: UUID, surface: String, now: Date = Date()) {
        if attentionViewers[surface]?.sessionID == id { return }
        attentionViewers[surface] = AttentionViewer(sessionID: id, since: now)
        acknowledgeVisibleSessions(now: now)
    }

    /// A surface stopped showing whatever it showed.
    func endViewing(surface: String) {
        attentionViewers.removeValue(forKey: surface)
    }

    /// The app came to the front: whatever is on screen has now been seen.
    func applicationDidBecomeActive(now: Date = Date()) {
        // Visibility restarts with the activation, so the dwell is measured
        // from the moment the user could actually see the window.
        for (surface, viewer) in attentionViewers {
            attentionViewers[surface] = AttentionViewer(sessionID: viewer.sessionID, since: max(viewer.since, now))
        }
        acknowledgeVisibleSessions(now: now)
    }

    /// Acknowledges every visible session that has been visible for the dwell
    /// since its latest occurrence, and schedules a second look for the rest.
    func acknowledgeVisibleSessions(now: Date = Date()) {
        let settings = attentionSettings()
        guard settings.acknowledge.mode == .onView, appIsActive() else { return }
        let dwell = settings.acknowledge.viewDwell
        var nextCheck: TimeInterval?
        for viewer in attentionViewers.values {
            let entry = attentionLedger.entry(viewer.sessionID)
            guard !entry.isAcknowledged || entry.unread != nil else { continue }
            let due = max(viewer.since, entry.occurredAt).addingTimeInterval(dwell)
            if due <= now {
                acknowledge(viewer.sessionID, origin: .view)
            } else {
                let wait = due.timeIntervalSince(now)
                nextCheck = min(nextCheck ?? wait, wait)
            }
        }
        if let nextCheck, scheduleAcknowledgementChecks {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(nextCheck * 1000) + 20))
                self?.acknowledgeVisibleSessions()
            }
        }
    }

    enum AcknowledgeOrigin: Sendable {
        /// The session was on screen.
        case view
        /// A new turn started: the user replied, or the agent picked up.
        case reply
        /// Read in the Attention Center.
        case center
        /// An explicit "mark as seen" (and the legacy `clearAttention`).
        case explicit
    }

    /// Marks the session's latest occurrence seen, if the mode allows it from
    /// this origin, and reads its Attention Center rows with it.
    @discardableResult
    func acknowledge(_ id: UUID, origin: AcknowledgeOrigin) -> Bool {
        let mode = attentionSettings().acknowledge.mode
        switch (origin, mode) {
        case (.view, .onReply), (.view, .never), (.center, .never):
            return false
        default:
            break
        }
        guard attentionLedger.acknowledge(id) else { return false }
        syncUnseenAttention()
        if origin != .center {
            attentionCenter?.markRead(sessionID: id, notify: false)
        }
        return true
    }

    // MARK: - Recording

    /// A status change entered a state that raises a trigger.
    func recordStatusOccurrence(_ status: AgentSessionStatus, previous: AgentSessionStatus, for id: UUID) {
        if let trigger = AttentionTrigger.forStatus(status) {
            attentionLedger.occur(id, trigger: trigger, unread: false, at: Date())
            syncUnseenAttention()
            acknowledgeIfOnScreen(id)
        } else if status == .thinking || status == .running,
                  previous != .thinking, previous != .running {
            // Working again: whatever the session wanted has been answered.
            acknowledge(id, origin: .reply)
        }
    }

    /// An event worth a notification: marks the row per its rule, whatever the
    /// notification policy then decides about the banner.
    @discardableResult
    func recordEventOccurrence(_ event: NotificationEvent, for id: UUID, now: Date = Date()) -> Bool {
        let settings = attentionSettings()
        let trigger = AttentionTrigger.forEvent(event)
        guard settings.rule(trigger).mark else { return false }
        if isDirectedByUncoilAuto(id) && !settings.markDirectedSessions { return false }
        attentionLedger.occur(id, trigger: trigger, unread: true, at: now)
        syncUnseenAttention()
        acknowledgeIfOnScreen(id)
        return true
    }

    private func acknowledgeIfOnScreen(_ id: UUID) {
        guard visibleSessionIDs.contains(id) else { return }
        acknowledgeVisibleSessions()
    }

    func syncUnseenAttention() {
        let unread = attentionLedger.unreadSessions
        if unseenAttention != unread { unseenAttention = unread }
        recomputeAttentionBudget()
    }

    // MARK: - Budget

    /// Re-decides which marked rows may move. Called on every change that can
    /// alter a row's appearance; publishes only when the answer changed.
    func recomputeAttentionBudget() {
        let settings = attentionSettings()
        let environment = AttentionEnvironment()
        var candidates: [AttentionBudget.Candidate] = []
        var ids = Set(statuses.keys)
        ids.formUnion(attentionLedger.entries.keys)
        for id in ids {
            let appearance = attentionAppearance(for: id, settings: settings, environment: environment)
            guard appearance.isMarked, appearance.animate else { continue }
            candidates.append(.init(
                id: id,
                priority: appearance.priority,
                occurredAt: attentionLedger.entry(id).occurredAt
            ))
        }
        let allowed = AttentionBudget.animating(candidates, limit: settings.animation.maxSimultaneous)
        if animatingAttention != allowed { animatingAttention = allowed }
    }
}
