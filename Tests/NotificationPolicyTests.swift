import XCTest
@testable import Uncoil

/// The rules behind every banner: dedup, reminders, quiet hours and the
/// delivery filters. All pure, so the clock is injected rather than waited on.
final class NotificationPolicyTests: XCTestCase {
    private let session = UUID()
    private let project = UUID()

    private var now: Date {
        // A fixed midday so quiet-hours tests are not affected by the real time.
        Calendar.current.date(
            from: DateComponents(year: 2026, month: 7, day: 26, hour: 12, minute: 0)
        )!
    }

    private func decide(
        _ event: NotificationEvent = .input,
        prefs: NotificationPrefs,
        attempt: NotificationAttempt = NotificationAttempt(),
        context: NotificationPolicy.Context? = nil
    ) -> NotificationDecision {
        NotificationPolicy.decide(
            event: event,
            projectID: project,
            sessionID: session,
            prefs: prefs,
            attempt: attempt,
            context: context ?? .init(now: now)
        )
    }

    // MARK: - Master switches

    func testDefaultsSendTheFirstBanner() {
        let decision = decide(prefs: NotificationPrefs())
        XCTAssertNotNil(decision.dispatch)
        XCTAssertEqual(decision.dispatch?.attempt, 1)
        XCTAssertFalse(decision.dispatch?.isReminder ?? true)
    }

    func testMasterSwitchSuppressesEverything() {
        var prefs = NotificationPrefs()
        prefs.enabled = false
        XCTAssertEqual(decide(prefs: prefs).suppression, .masterOff)
    }

    func testPerEventSwitchSuppressesOnlyThatEvent() {
        var prefs = NotificationPrefs()
        prefs.update(.turnCompleted) { $0.enabled = false }
        XCTAssertEqual(decide(.turnCompleted, prefs: prefs).suppression, .eventOff)
        XCTAssertNotNil(decide(.input, prefs: prefs).dispatch)
    }

    func testProjectOverrideSuppresses() {
        var prefs = NotificationPrefs()
        prefs.perProject[project] = .init(enabled: false)
        XCTAssertEqual(decide(prefs: prefs).suppression, .projectOff)
    }

    // MARK: - Priority and sound resolution

    func testEventOverrideBeatsProjectAndGlobal() {
        var prefs = NotificationPrefs()
        prefs.priority = .low
        prefs.perProject[project] = .init(priority: .normal, sound: "Glass")
        prefs.update(.input) { $0.priority = .high; $0.sound = "Ping" }

        let dispatch = decide(prefs: prefs).dispatch
        XCTAssertEqual(dispatch?.priority, .high)
        XCTAssertEqual(dispatch?.sound, "Ping")
    }

    func testProjectOverrideBeatsGlobalWhenEventIsUnset() {
        var prefs = NotificationPrefs()
        prefs.priority = .low
        prefs.sound = "default"
        prefs.perProject[project] = .init(priority: .high, sound: "Glass")

        let dispatch = decide(prefs: prefs).dispatch
        XCTAssertEqual(dispatch?.priority, .high)
        XCTAssertEqual(dispatch?.sound, "Glass")
    }

    // MARK: - Dedup

    func testSecondEventForTheSameStateIsDeduped() {
        let prefs = NotificationPrefs()
        let attempt = NotificationAttempt(count: 1, lastSentAt: now)
        XCTAssertEqual(decide(prefs: prefs, attempt: attempt).suppression, .alreadySent)
    }

    // MARK: - Reminders

    func testReminderIsSkippedWhenRemindersAreOff() {
        let prefs = NotificationPrefs()  // reminders default to off
        let decision = decide(
            prefs: prefs,
            attempt: NotificationAttempt(count: 1, lastSentAt: now.addingTimeInterval(-3600)),
            context: .init(now: now, isReminderPass: true)
        )
        XCTAssertEqual(decision.suppression, .reminderOff)
    }

    func testReminderFiresOnceTheIntervalHasPassed() {
        var prefs = NotificationPrefs()
        prefs.reminders.enabled = true
        prefs.reminders.intervalMinutes = 5

        let tooEarly = decide(
            prefs: prefs,
            attempt: NotificationAttempt(count: 1, lastSentAt: now.addingTimeInterval(-4 * 60)),
            context: .init(now: now, isReminderPass: true)
        )
        XCTAssertEqual(tooEarly.suppression, .reminderNotDue)

        let due = decide(
            prefs: prefs,
            attempt: NotificationAttempt(count: 1, lastSentAt: now.addingTimeInterval(-5 * 60)),
            context: .init(now: now, isReminderPass: true)
        )
        XCTAssertEqual(due.dispatch?.isReminder, true)
        XCTAssertEqual(due.dispatch?.attempt, 2)
    }

    func testReminderStopsAtTheConfiguredLimit() {
        var prefs = NotificationPrefs()
        prefs.reminders.enabled = true
        prefs.reminders.intervalMinutes = 5
        prefs.reminders.maxCount = 2

        let context = NotificationPolicy.Context(now: now, isReminderPass: true)
        let long = now.addingTimeInterval(-3600)

        // count 1 and 2 are the first and second reminders; 3 is over the limit.
        XCTAssertNotNil(decide(
            prefs: prefs, attempt: .init(count: 1, lastSentAt: long), context: context
        ).dispatch)
        XCTAssertNotNil(decide(
            prefs: prefs, attempt: .init(count: 2, lastSentAt: long), context: context
        ).dispatch)
        XCTAssertEqual(
            decide(prefs: prefs, attempt: .init(count: 3, lastSentAt: long), context: context)
                .suppression,
            .reminderLimit
        )
    }

    func testUnlimitedRemindersNeverHitTheLimit() {
        var prefs = NotificationPrefs()
        prefs.reminders.enabled = true
        prefs.reminders.maxCount = 0

        let decision = decide(
            prefs: prefs,
            attempt: .init(count: 99, lastSentAt: now.addingTimeInterval(-3600)),
            context: .init(now: now, isReminderPass: true)
        )
        XCTAssertNotNil(decision.dispatch)
    }

    func testMomentaryEventsAreNeverReminded() {
        var prefs = NotificationPrefs()
        prefs.reminders.enabled = true
        XCTAssertFalse(prefs.remindsAbout(.turnCompleted))
        XCTAssertTrue(prefs.remindsAbout(.input))

        let decision = decide(
            .turnCompleted,
            prefs: prefs,
            attempt: .init(count: 1, lastSentAt: now.addingTimeInterval(-3600)),
            context: .init(now: now, isReminderPass: true)
        )
        XCTAssertEqual(decision.suppression, .reminderOff)
    }

    func testPerEventReminderOptOut() {
        var prefs = NotificationPrefs()
        prefs.reminders.enabled = true
        prefs.update(.input) { $0.remind = false }
        XCTAssertFalse(prefs.remindsAbout(.input))
        XCTAssertTrue(prefs.remindsAbout(.permission))
    }

    // MARK: - Quiet hours

    func testQuietHoursWrapAroundMidnight() {
        var quiet = QuietHours()
        quiet.enabled = true
        quiet.startMinute = 23 * 60
        quiet.endMinute = 8 * 60

        func at(_ hour: Int) -> Date {
            Calendar.current.date(
                from: DateComponents(year: 2026, month: 7, day: 26, hour: hour)
            )!
        }
        XCTAssertTrue(quiet.contains(at(23)))
        XCTAssertTrue(quiet.contains(at(2)))
        XCTAssertTrue(quiet.contains(at(7)))
        XCTAssertFalse(quiet.contains(at(8)))
        XCTAssertFalse(quiet.contains(at(12)))
    }

    func testQuietHoursSuppressUnlessHighPriorityIsExempt() {
        var prefs = NotificationPrefs()
        prefs.quietHours.enabled = true
        prefs.quietHours.startMinute = 0
        prefs.quietHours.endMinute = 23 * 60 + 59
        prefs.quietHours.allowHighPriority = true

        XCTAssertEqual(decide(prefs: prefs).suppression, .quietHours)

        prefs.update(.input) { $0.priority = .high }
        XCTAssertNotNil(decide(prefs: prefs).dispatch)

        prefs.quietHours.allowHighPriority = false
        XCTAssertEqual(decide(prefs: prefs).suppression, .quietHours)
    }

    // MARK: - Delivery filters

    func testOnlyWhenBackgrounded() {
        var prefs = NotificationPrefs()
        prefs.onlyWhenBackgrounded = true

        XCTAssertEqual(
            decide(prefs: prefs, context: .init(now: now, appIsActive: true)).suppression,
            .appActive
        )
        XCTAssertNotNil(
            decide(prefs: prefs, context: .init(now: now, appIsActive: false)).dispatch
        )
    }

    func testVisibleSessionIsSuppressedOnlyWhileTheAppIsFrontmost() {
        var prefs = NotificationPrefs()
        prefs.suppressForVisibleSession = true

        XCTAssertEqual(
            decide(prefs: prefs, context: .init(
                now: now, appIsActive: true, visibleSessionID: session
            )).suppression,
            .visibleSession
        )
        // Same session on screen, but Uncoil is in the background: the user
        // cannot see it, so the banner is what tells them.
        XCTAssertNotNil(
            decide(prefs: prefs, context: .init(
                now: now, appIsActive: false, visibleSessionID: session
            )).dispatch
        )
    }

    // MARK: - Ledger

    func testLedgerRecordsClearsAndListsPendingEntries() {
        var ledger = NotificationLedger()
        XCTAssertEqual(ledger.attempt(sessionID: session, event: .input).count, 0)

        ledger.record(sessionID: session, event: .input, at: now)
        ledger.record(sessionID: session, event: .input, at: now.addingTimeInterval(60))
        let attempt = ledger.attempt(sessionID: session, event: .input)
        XCTAssertEqual(attempt.count, 2)
        XCTAssertEqual(attempt.lastSentAt, now.addingTimeInterval(60))

        let other = UUID()
        ledger.record(sessionID: other, event: .permission, at: now)
        XCTAssertEqual(ledger.pending().count, 2)
        XCTAssertTrue(ledger.pending().contains { $0.sessionID == session && $0.event == .input })
        XCTAssertTrue(ledger.pending().contains { $0.sessionID == other && $0.event == .permission })

        ledger.clear(sessionID: session, event: .input)
        XCTAssertEqual(ledger.attempt(sessionID: session, event: .input).count, 0)

        ledger.clear(sessionID: other)
        XCTAssertTrue(ledger.pending().isEmpty)
    }

    // MARK: - Persistence

    func testPrefsDecodeFromSettingsWrittenBeforePerEventPrefsExisted() throws {
        // The old shape, byte for byte — `perProject` really is an array on
        // disk, because a dictionary with non-String keys is what JSONEncoder
        // flattens into one. A synthesised decoder would throw on the missing keys,
        // and because SettingsStore decodes with `try?` that would silently wipe
        // every other setting — the reason this decoder is written by hand.
        let legacy = """
        {
          "enabled": true,
          "notifyPermission": true,
          "notifyInput": false,
          "notifyTurnCompleted": true,
          "priority": "high",
          "sound": "Glass",
          "perProject": []
        }
        """.data(using: .utf8)!

        let prefs = try JSONDecoder().decode(NotificationPrefs.self, from: legacy)
        XCTAssertTrue(prefs.enabled)
        XCTAssertEqual(prefs.priority, .high)
        XCTAssertEqual(prefs.sound, "Glass")
        // The retired flag survived as a per-event override.
        XCTAssertFalse(prefs.isEnabled(.input))
        XCTAssertTrue(prefs.isEnabled(.permission))
        // Everything new fell back to its default.
        XCTAssertFalse(prefs.reminders.enabled)
        XCTAssertFalse(prefs.quietHours.enabled)
        XCTAssertTrue(prefs.groupByProject)
    }

    func testPrefsRoundTrip() throws {
        var prefs = NotificationPrefs()
        prefs.reminders.enabled = true
        prefs.reminders.intervalMinutes = 7
        prefs.reminders.maxCount = 0
        prefs.quietHours.enabled = true
        prefs.quietHours.startMinute = 90
        prefs.onlyWhenBackgrounded = true
        prefs.update(.problem) { $0.priority = .low; $0.sound = "none" }

        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(NotificationPrefs.self, from: data)
        XCTAssertEqual(decoded, prefs)
    }
}

// MARK: - Marking is decided before, and apart from, the banner

@MainActor
extension NotificationPolicyTests {
    private func markingStore(_ change: (inout AttentionSettings) -> Void = { _ in }) -> SessionStore {
        var settings = AttentionSettings.default
        change(&settings)
        let store = SessionStore()
        store.attentionSettings = { settings }
        store.appIsActive = { false }
        store.scheduleAcknowledgementChecks = false
        return store
    }

    private func send(
        _ store: SessionStore,
        _ event: NotificationEvent,
        session: UUID,
        prefs: NotificationPrefs = NotificationPrefs(),
        reminder: Bool = false,
        at date: Date? = nil
    ) -> NotificationDecision {
        store.notify(
            event, title: "p", body: "b", projectID: project, sessionID: session, prefs: prefs,
            context: .init(now: date ?? now, appIsActive: false, isReminderPass: reminder)
        )
    }

    func testMasterOffStillMarksSidebarWhenUnreadRuleOn() {
        let store = markingStore()
        var prefs = NotificationPrefs()
        prefs.enabled = false
        let id = UUID()
        XCTAssertEqual(send(store, .turnCompleted, session: id, prefs: prefs).suppression, .masterOff)
        XCTAssertTrue(store.unseenAttention.contains(id), "notifications off is not marks off")
        XCTAssertEqual(store.attentionAppearance(for: id).trigger, .turnDone)
    }

    func testQuietHoursAndForegroundStillMark() {
        let store = markingStore()
        var prefs = NotificationPrefs()
        prefs.onlyWhenBackgrounded = true
        let id = UUID()
        let decision = store.notify(
            .problem, title: "p", body: "b", projectID: project, sessionID: id, prefs: prefs,
            context: .init(now: now, appIsActive: true)
        )
        XCTAssertEqual(decision.suppression, .appActive)
        XCTAssertTrue(store.unseenAttention.contains(id))
    }

    func testSidebarRuleOffDoesNotMarkEvenWhenBannerSent() {
        let store = markingStore { $0.update(.turnDone) { $0.mark = false } }
        let id = UUID()
        XCTAssertNotNil(send(store, .turnCompleted, session: id).dispatch, "the banner still goes out")
        XCTAssertFalse(store.unseenAttention.contains(id))
        XCTAssertFalse(store.attentionAppearance(for: id).isMarked)
    }

    func testDirectedSessionNotMarkedByDefault() {
        let directed = UUID()
        let store = markingStore()
        store.isDirectedByUncoilAuto = { $0 == directed }
        _ = send(store, .turnCompleted, session: directed)
        store.setStatus(.waitingForInput, for: directed)
        XCTAssertFalse(store.unseenAttention.contains(directed))
        XCTAssertFalse(store.attentionAppearance(for: directed).isMarked, "an orchestrated child does not blink")

        let opted = markingStore { $0.markDirectedSessions = true }
        opted.isDirectedByUncoilAuto = { $0 == directed }
        _ = send(opted, .turnCompleted, session: directed)
        XCTAssertTrue(opted.attentionAppearance(for: directed).isMarked)
    }

    func testReminderDoesNotReMark() {
        let store = markingStore()
        let id = UUID()
        store.setStatus(.waitingForInput, for: id)
        _ = send(store, .input, session: id)
        let occurrences = store.attentionLedger.entry(id).occurrence
        store.clearAttention(id)
        XCTAssertFalse(store.attentionAppearance(for: id).isMarked)

        var prefs = NotificationPrefs()
        prefs.reminders.enabled = true
        prefs.reminders.intervalMinutes = 1
        store.sweepReminders(
            prefs: prefs,
            projectID: { _ in self.project },
            projectName: { _ in "p" },
            sessionTitle: { _ in "s" },
            now: now.addingTimeInterval(120),
            appIsActive: false
        )
        XCTAssertEqual(store.attentionLedger.entry(id).occurrence, occurrences, "a reminder is not a new occurrence")
        XCTAssertFalse(store.attentionAppearance(for: id).isMarked)
    }

    // MARK: Channels

    func testDefaultChannelsAreBannerAndSound() {
        let dispatch = decide(prefs: NotificationPrefs()).dispatch
        XCTAssertEqual(dispatch?.channels, [.banner, .sound])
    }

    func testSoundOffSendsASilentBanner() {
        var prefs = NotificationPrefs()
        prefs.channels.sound = false
        let dispatch = decide(prefs: prefs).dispatch
        XCTAssertEqual(dispatch?.channels, [.banner])
        XCTAssertEqual(dispatch?.sound, "none")
    }

    func testPerEventChannelOverridesTheGlobalSwitch() {
        var prefs = NotificationPrefs()
        prefs.setChannel(.banner, for: .turnCompleted, false)
        prefs.setChannel(.dockBounce, for: .permission, true)
        XCTAssertEqual(decide(.turnCompleted, prefs: prefs).dispatch?.channels, [.sound])
        XCTAssertEqual(decide(.permission, prefs: prefs).dispatch?.channels, [.banner, .sound, .dockBounce])
        XCTAssertEqual(decide(.input, prefs: prefs).dispatch?.channels, [.banner, .sound])
    }

    func testEveryChannelOffSendsNothing() {
        var prefs = NotificationPrefs()
        prefs.channels.banner = false
        prefs.channels.sound = false
        XCTAssertEqual(decide(prefs: prefs).suppression, .noChannel)
    }

    func testCountedChannelsFollowTheirSwitches() {
        var prefs = NotificationPrefs()
        XCTAssertTrue(NotificationPolicy.counts(.permission, on: .dockBadge, prefs: prefs))
        prefs.setChannel(.dockBadge, for: .permission, false)
        XCTAssertFalse(NotificationPolicy.counts(.permission, on: .dockBadge, prefs: prefs))
        prefs.enabled = false
        XCTAssertFalse(NotificationPolicy.counts(.input, on: .dockBadge, prefs: prefs), "master off clears the badge")
        XCTAssertTrue(NotificationPolicy.counts(.input, on: .menuBarCount, prefs: prefs), "the menu bar is the monitor's own")
        prefs.setChannel(.menuBarCount, for: .input, false)
        XCTAssertFalse(NotificationPolicy.counts(.input, on: .menuBarCount, prefs: prefs))
    }

    func testMenuBarCountIsFilteredNotDuplicated() {
        var summary = MenuBarSummary()
        summary.waitingPermission = 2
        summary.waitingInput = 3
        summary.problems = 1
        var prefs = NotificationPrefs()
        prefs.setChannel(.menuBarCount, for: .input, false)
        let filtered = summary.filtered(by: prefs)
        XCTAssertEqual(filtered.waitingPermission, 2)
        XCTAssertEqual(filtered.waitingInput, 0)
        XCTAssertEqual(filtered.problems, 1)
        XCTAssertEqual(summary.filtered(by: NotificationPrefs()), summary)
    }

    func testChannelsRoundTripAndOldFilesLoad() throws {
        var prefs = NotificationPrefs()
        prefs.channels.dockBadge = false
        prefs.setChannel(.dockBounce, for: .permission, true)
        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(NotificationPrefs.self, from: data)
        XCTAssertEqual(decoded, prefs)
        let old = try JSONDecoder().decode(NotificationPrefs.self, from: Data(#"{"enabled":true}"#.utf8))
        XCTAssertEqual(old.channels, NotificationChannels())
    }
}
