import XCTest
@testable import Uncoil

/// The session status state machine. Every handler used to set a status
/// directly, so a hook that arrived after a session was closed — or while it
/// was asleep — put the row back to "Running" with no process behind it.
@MainActor
final class SessionStatusTransitionTests: XCTestCase {
    private let stopped: [AgentSessionStatus] = [.terminated, .suspended, .hibernated]
    private let live: [AgentSessionStatus] = [
        .idle, .thinking, .running, .waitingForPermission, .waitingForInput,
        .waitingForSubagents, .completed,
    ]

    func testEndingIsAlwaysLegal() {
        for status in stopped + live + [.unknown] {
            XCTAssertTrue(status.allowsTransition(to: .terminated, from: .event), "\(status)")
        }
    }

    func testEventsMoveFreelyBetweenLiveStates() {
        for from in live + [.unknown] {
            for to in live {
                XCTAssertTrue(from.allowsTransition(to: to, from: .event), "\(from) → \(to)")
            }
        }
    }

    func testEventsCannotReviveAStoppedSession() {
        for from in stopped {
            for to in live {
                XCTAssertFalse(from.allowsTransition(to: to, from: .event), "\(from) → \(to)")
            }
        }
    }

    func testEventsCannotSleepASessionOrMakeItUnknown() {
        for to: AgentSessionStatus in [.suspended, .hibernated, .unknown] {
            XCTAssertFalse(AgentSessionStatus.running.allowsTransition(to: to, from: .event), "\(to)")
        }
    }

    func testLifecycleMayMoveAnywhere() {
        for from in stopped + live + [.unknown] {
            for to in stopped + live + [.unknown] {
                XCTAssertTrue(from.allowsTransition(to: to, from: .lifecycle), "\(from) → \(to)")
            }
        }
    }

    // MARK: - Through the store

    func testLateHookAfterCloseIsIgnored() {
        let store = SessionStore()
        let id = UUID()
        store.setStatus(.running, for: id)
        store.setStatus(.terminated, detail: "closed", for: id)

        XCTAssertFalse(store.setStatus(.running, detail: "tool: Bash", for: id))
        XCTAssertEqual(store.status(of: id), .terminated)
        XCTAssertEqual(store.detail(of: id), "closed")
    }

    func testHookDuringSleepIsIgnoredAndWakeRestoresIt() {
        let store = SessionStore()
        let id = UUID()
        store.setStatus(.hibernated, origin: .lifecycle, for: id)

        store.setStatus(.thinking, for: id)
        XCTAssertEqual(store.status(of: id), .hibernated)

        store.setStatus(.idle, origin: .lifecycle, for: id)
        store.setStatus(.thinking, for: id)
        XCTAssertEqual(store.status(of: id), .thinking)
    }

    func testRelaunchRevivesAClosedSession() {
        let store = SessionStore()
        let id = UUID()
        store.setStatus(.terminated, for: id)
        XCTAssertTrue(store.setStatus(.idle, origin: .lifecycle, for: id))
        XCTAssertEqual(store.status(of: id), .idle)
    }

    func testRestoredSessionAcceptsHooksBeforeTheHandshake() {
        let store = SessionStore()
        let id = UUID()
        XCTAssertEqual(store.status(of: id), .unknown)
        store.setStatus(.running, for: id)
        XCTAssertEqual(store.status(of: id), .running)
    }
}

// MARK: - Acknowledgement ledger

/// What "seen" means for the sidebar mark: an occurrence counter per session
/// and the occurrence last acknowledged.
@MainActor
extension SessionStatusTransitionTests {
    private func attentionStore(
        _ change: (inout AttentionSettings) -> Void = { _ in },
        active: Bool = true
    ) -> SessionStore {
        var settings = AttentionSettings.default
        change(&settings)
        let store = SessionStore()
        store.attentionSettings = { settings }
        store.appIsActive = { active }
        store.scheduleAcknowledgementChecks = false
        return store
    }

    private func marked(_ store: SessionStore, _ id: UUID) -> Bool {
        store.attentionAppearance(for: id).isMarked
    }

    func testViewClearsTheInputMarkUntilTheNextOccurrence() {
        let store = attentionStore()
        let id = UUID()
        store.setStatus(.waitingForInput, for: id)
        XCTAssertTrue(marked(store, id))

        store.beginViewing(id, surface: "main")
        XCTAssertFalse(marked(store, id), "looked at, so no longer news")
        store.endViewing(surface: "main")
        XCTAssertFalse(marked(store, id), "and leaving does not bring it back")

        store.setStatus(.thinking, for: id)
        store.setStatus(.waitingForInput, for: id)
        XCTAssertTrue(marked(store, id), "the next turn is a new occurrence")
    }

    func testANewEventOccurrenceReMarksAViewedSession() {
        let store = attentionStore()
        let id = UUID()
        store.setStatus(.idle, for: id)
        store.recordEventOccurrence(.turnCompleted, for: id)
        XCTAssertTrue(marked(store, id))
        XCTAssertTrue(store.unseenAttention.contains(id))
        store.beginViewing(id, surface: "main")
        store.endViewing(surface: "main")
        XCTAssertFalse(marked(store, id))
        XCTAssertFalse(store.unseenAttention.contains(id))

        store.recordEventOccurrence(.turnCompleted, for: id)
        XCTAssertTrue(marked(store, id))
    }

    func testPermissionIsNotClearedByViewing() {
        let store = attentionStore()
        let id = UUID()
        store.setStatus(.waitingForPermission, for: id)
        store.beginViewing(id, surface: "main")
        XCTAssertTrue(marked(store, id), "a permission request is answered, not seen")
        store.setStatus(.running, for: id)
        XCTAssertFalse(marked(store, id))
    }

    func testAnEventOnTheVisibleSessionIsAcknowledgedImmediately() {
        let store = attentionStore()
        let id = UUID()
        store.beginViewing(id, surface: "main")
        store.setStatus(.waitingForInput, for: id)
        XCTAssertFalse(marked(store, id))
        store.recordEventOccurrence(.turnCompleted, for: id)
        XCTAssertFalse(marked(store, id))
        XCTAssertFalse(store.unseenAttention.contains(id))
    }

    func testAPopoutWindowCountsAsViewing() {
        let store = attentionStore()
        let main = UUID(), popped = UUID()
        store.setStatus(.waitingForInput, for: popped)
        store.beginViewing(main, surface: "main.a")
        XCTAssertTrue(marked(store, popped))
        store.beginViewing(popped, surface: "popout.b")
        XCTAssertFalse(marked(store, popped))
        XCTAssertEqual(store.visibleSessionIDs, [main, popped])
        store.endViewing(surface: "popout.b")
        XCTAssertEqual(store.visibleSessionIDs, [main])
    }

    func testASplitPaneCountsAsViewing() {
        let store = attentionStore()
        let id = UUID()
        store.recordEventOccurrence(.problem, for: id)
        store.beginViewing(id, surface: "split.x")
        XCTAssertFalse(marked(store, id))
    }

    func testTheDwellIsRespected() {
        let store = attentionStore { $0.acknowledge.viewDwell = 2 }
        let id = UUID()
        store.setStatus(.waitingForInput, for: id)
        let start = Date()
        store.beginViewing(id, surface: "main", now: start)
        XCTAssertTrue(marked(store, id), "a glance is not a look")
        store.acknowledgeVisibleSessions(now: start.addingTimeInterval(1))
        XCTAssertTrue(marked(store, id))
        store.acknowledgeVisibleSessions(now: start.addingTimeInterval(2.5))
        XCTAssertFalse(marked(store, id))
    }

    func testNothingIsSeenWhileUncoilIsInTheBackground() {
        var active = false
        let store = attentionStore()
        store.appIsActive = { active }
        let id = UUID()
        store.setStatus(.waitingForInput, for: id)
        store.beginViewing(id, surface: "main")
        XCTAssertTrue(marked(store, id))
        XCTAssertTrue(store.visibleSessionIDs.isEmpty)
        active = true
        store.applicationDidBecomeActive()
        XCTAssertFalse(marked(store, id), "coming back to the window is looking at it")
    }

    func testReplyModeIgnoresLookingButClearsOnTheNextTurn() {
        let store = attentionStore { $0.acknowledge.mode = .onReply }
        let id = UUID()
        store.setStatus(.idle, for: id)
        store.recordEventOccurrence(.turnCompleted, for: id)
        store.beginViewing(id, surface: "main")
        XCTAssertTrue(marked(store, id))
        store.setStatus(.thinking, for: id)
        XCTAssertFalse(marked(store, id))
    }

    func testTheLegacyWrappersStillWork() {
        let store = attentionStore()
        let id = UUID()
        store.markAttention(id)
        XCTAssertTrue(store.unseenAttention.contains(id))
        store.clearAttention(id)
        XCTAssertFalse(store.unseenAttention.contains(id))
    }
}
