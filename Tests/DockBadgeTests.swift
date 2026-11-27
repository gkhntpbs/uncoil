import XCTest
@testable import Uncoil

/// The Dock badge counts sessions with something unacknowledged whose event
/// has the badge channel on — derived from state, so seeing a session clears
/// it at once.
@MainActor
final class DockBadgeTests: XCTestCase {
    private func store() -> SessionStore {
        let store = SessionStore()
        store.attentionSettings = { .default }
        store.appIsActive = { true }
        store.scheduleAcknowledgementChecks = false
        return store
    }

    private func count(_ store: SessionStore, prefs: NotificationPrefs = NotificationPrefs()) -> Int {
        DockBadge.count(statuses: store.statuses, ledger: store.attentionLedger, prefs: prefs)
    }

    func testCountsUnacknowledgedSessionsAndClearsOnAcknowledgement() {
        let sessions = store()
        let waiting = UUID(), finished = UUID(), quiet = UUID()
        sessions.setStatus(.waitingForInput, for: waiting)
        sessions.setStatus(.idle, for: finished)
        sessions.recordEventOccurrence(.turnCompleted, for: finished)
        sessions.setStatus(.running, for: quiet)
        XCTAssertEqual(count(sessions), 2)

        sessions.beginViewing(waiting, surface: "main")
        XCTAssertEqual(count(sessions), 1, "seen, so no longer counted")
        sessions.beginViewing(finished, surface: "main")
        XCTAssertEqual(count(sessions), 0)
    }

    func testAPermissionRequestCountsUntilItIsAnswered() {
        let sessions = store()
        let id = UUID()
        sessions.setStatus(.waitingForPermission, for: id)
        sessions.beginViewing(id, surface: "main")
        XCTAssertEqual(count(sessions), 1)
        sessions.setStatus(.running, for: id)
        XCTAssertEqual(count(sessions), 0)
    }

    func testTheBadgeChannelAndTheMasterSwitchDecide() {
        let sessions = store()
        let input = UUID(), done = UUID()
        sessions.setStatus(.waitingForInput, for: input)
        sessions.recordEventOccurrence(.turnCompleted, for: done)

        var prefs = NotificationPrefs()
        prefs.setChannel(.dockBadge, for: .turnCompleted, false)
        XCTAssertEqual(count(sessions, prefs: prefs), 1)

        prefs.channels.dockBadge = false
        XCTAssertEqual(count(sessions, prefs: prefs), 0)

        var off = NotificationPrefs()
        off.enabled = false
        XCTAssertEqual(count(sessions, prefs: off), 0, "notifications fully off clears the badge too")
    }

    func testLabelAndTestGuard() {
        XCTAssertNil(DockBadge.label(for: 0))
        XCTAssertEqual(DockBadge.label(for: 3), "3")
        XCTAssertFalse(DockBadge.isAllowed, "never touches the real Dock from a test run")
    }

    func testTheLiveBadgeFollowsTheStore() async {
        let sessions = store()
        let badge = DockBadge(sessions: sessions, prefs: { NotificationPrefs() })
        let id = UUID()
        sessions.setStatus(.waitingForInput, for: id)
        badge.refresh()
        XCTAssertEqual(badge.lastLabel, "1")
        sessions.beginViewing(id, surface: "main")
        badge.refresh()
        XCTAssertNil(badge.lastLabel)
    }
}
