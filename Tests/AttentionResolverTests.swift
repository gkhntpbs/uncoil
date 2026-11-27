import XCTest
@testable import Uncoil

/// The one answer every attention surface draws from. Table-driven so each
/// rule — what marks, what moves, what clears — is visible as a row.
final class AttentionResolverTests: XCTestCase {
    private func resolve(
        _ status: AgentSessionStatus,
        acknowledged: Bool = false,
        unread: AttentionTrigger? = nil,
        directed: Bool = false,
        settings: AttentionSettings = .default,
        environment: AttentionEnvironment = AttentionEnvironment()
    ) -> AttentionAppearance {
        AttentionResolver.resolve(
            status: status,
            acknowledged: acknowledged,
            unread: unread,
            directed: directed,
            settings: settings,
            environment: environment
        )
    }

    func testDefaultTable() {
        struct Case {
            let status: AgentSessionStatus
            let acknowledged: Bool
            let unread: AttentionTrigger?
            let expected: AttentionTrigger?
        }
        let cases: [Case] = [
            Case(status: .waitingForPermission, acknowledged: false, unread: nil, expected: .permission),
            // Looking does not answer a permission request.
            Case(status: .waitingForPermission, acknowledged: true, unread: nil, expected: .permission),
            Case(status: .waitingForInput, acknowledged: false, unread: nil, expected: .input),
            // Looking does clear a finished turn, until the next one.
            Case(status: .waitingForInput, acknowledged: true, unread: nil, expected: nil),
            Case(status: .waitingForBackground, acknowledged: false, unread: nil, expected: .backgroundWait),
            // Not marked by default: sub-agents working is not the user's turn.
            Case(status: .waitingForSubagents, acknowledged: false, unread: nil, expected: nil),
            Case(status: .idle, acknowledged: false, unread: .turnDone, expected: .turnDone),
            Case(status: .idle, acknowledged: true, unread: .turnDone, expected: nil),
            Case(status: .idle, acknowledged: false, unread: .problem, expected: .problem),
            Case(status: .idle, acknowledged: false, unread: nil, expected: nil),
            Case(status: .running, acknowledged: false, unread: nil, expected: nil),
            // The more urgent of two wins.
            Case(status: .waitingForInput, acknowledged: false, unread: .turnDone, expected: .input),
            Case(status: .waitingForPermission, acknowledged: false, unread: .problem, expected: .permission),
        ]
        for item in cases {
            let appearance = resolve(item.status, acknowledged: item.acknowledged, unread: item.unread)
            XCTAssertEqual(appearance.trigger, item.expected, "\(item.status) ack=\(item.acknowledged) unread=\(String(describing: item.unread))")
            XCTAssertEqual(appearance.isMarked, item.expected != nil)
        }
    }

    func testPermissionOnlyModeMarksNothingElse() {
        var settings = AttentionSettings.default
        settings.applyPermissionOnly()
        XCTAssertEqual(resolve(.waitingForPermission, settings: settings).trigger, .permission)
        XCTAssertNil(resolve(.waitingForInput, settings: settings).trigger)
        XCTAssertNil(resolve(.idle, unread: .turnDone, settings: settings).trigger)
        XCTAssertNil(resolve(.idle, unread: .unread, settings: settings).trigger)
        XCTAssertNil(resolve(.waitingForBackground, settings: settings).trigger)
    }

    func testBlinkingOffIsAStaticIndicator() {
        var settings = AttentionSettings.default
        settings.animation.enabled = false
        let appearance = resolve(.waitingForPermission, settings: settings)
        XCTAssertTrue(appearance.isMarked, "still marked")
        XCTAssertFalse(appearance.animate, "but still")
    }

    func testPerRuleMotionAndOverrides() {
        var settings = AttentionSettings.default
        settings.update(.input) {
            $0.animate = false
            $0.indicator = .dot
            $0.color = .token(.info)
        }
        let appearance = resolve(.waitingForInput, settings: settings)
        XCTAssertFalse(appearance.animate)
        XCTAssertEqual(appearance.indicator, .dot)
        XCTAssertEqual(appearance.color, .token(.info))
        XCTAssertTrue(resolve(.waitingForPermission, settings: settings).animate)
        XCTAssertEqual(resolve(.waitingForPermission, settings: settings).indicator, .borderAndWash)
    }

    func testPriorityDecidesBetweenTriggers() {
        var settings = AttentionSettings.default
        settings.update(.turnDone) { $0.priority = 99 }
        XCTAssertEqual(resolve(.waitingForInput, unread: .turnDone, settings: settings).trigger, .turnDone)
    }

    func testReduceMotionHoldsEverythingSolid() {
        let reduced = AttentionEnvironment(reduceMotion: true)
        let appearance = resolve(.waitingForPermission, environment: reduced)
        XCTAssertTrue(appearance.isMarked)
        XCTAssertFalse(appearance.animate)
        let orb = AttentionResolver.orb(status: .running, settings: .default, environment: reduced)
        XCTAssertFalse(orb.orbits)
        XCTAssertFalse(AttentionResolver.orb(status: .waitingForInput, settings: .default, environment: reduced).pulses)

        var ignoring = AttentionSettings.default
        ignoring.animation.respectReduceMotion = false
        XCTAssertTrue(resolve(.waitingForPermission, settings: ignoring, environment: reduced).animate)
    }

    func testDisabledAnimationsAndHiddenWindowsFreeze() {
        XCTAssertFalse(resolve(.waitingForPermission, environment: .init(disableAnimations: true)).animate)
        XCTAssertFalse(resolve(.waitingForPermission, environment: .init(windowVisible: false)).animate)
    }

    func testIncreaseContrastRaisesTheBorderFloor() {
        let normal = resolve(.waitingForPermission)
        let raised = resolve(.waitingForPermission, environment: .init(increaseContrast: true))
        XCTAssertLessThan(normal.borderOpacityLow, AttentionIndicatorSettings.increasedContrastMinimumBorder)
        XCTAssertEqual(raised.borderOpacityLow, AttentionIndicatorSettings.increasedContrastMinimumBorder)
        XCTAssertGreaterThanOrEqual(raised.borderOpacityHigh, raised.borderOpacityLow)
    }

    func testUncoilAutoChildrenAreQuietByDefault() {
        XCTAssertNil(resolve(.waitingForInput, directed: true).trigger)
        XCTAssertNil(resolve(.waitingForPermission, directed: true).trigger)
        var settings = AttentionSettings.default
        settings.markDirectedSessions = true
        XCTAssertEqual(resolve(.waitingForInput, directed: true, settings: settings).trigger, .input)
    }

    func testSidebarScopeOffUnmarksRowsButKeepsTheOrb() {
        var settings = AttentionSettings.default
        settings.scope.sidebarRows.color = false
        settings.update(.input) { $0.orb = .calm }
        let appearance = resolve(.waitingForInput, settings: settings)
        XCTAssertFalse(appearance.isMarked)
        XCTAssertEqual(appearance.orb, .calm)

        var still = AttentionSettings.default
        still.scope.sidebarRows.motion = false
        XCTAssertTrue(resolve(.waitingForPermission, settings: still).isMarked)
        XCTAssertFalse(resolve(.waitingForPermission, settings: still).animate)
    }

    func testOrbFollowsItsRuleAndScope() {
        var settings = AttentionSettings.default
        settings.update(.input) { $0.orb = .calm }
        settings.update(.permission) { $0.orb = .hidden }
        settings.scope.statusOrb.color = false
        let calm = AttentionResolver.orb(status: .waitingForInput, settings: settings, environment: .init())
        XCTAssertEqual(calm.displayed, .completed)
        XCTAssertFalse(calm.colorful)
        XCTAssertTrue(AttentionResolver.orb(status: .waitingForPermission, settings: settings, environment: .init()).hidden)
        settings.scope.statusOrb.motion = false
        XCTAssertFalse(AttentionResolver.orb(status: .running, settings: settings, environment: .init()).orbits)
    }

    func testRailAndMenuBarColourSwitches() {
        var settings = AttentionSettings.default
        XCTAssertTrue(AttentionResolver.railUsesColor(settings))
        XCTAssertTrue(AttentionResolver.menuBarUsesColor(settings))
        settings.scope.attentionRailColor = false
        settings.scope.menuBarIconColor = false
        XCTAssertFalse(AttentionResolver.railUsesColor(settings))
        XCTAssertFalse(AttentionResolver.menuBarUsesColor(settings))
    }

    func testIndicatorNoneLeavesTheRowUnmarked() {
        var settings = AttentionSettings.default
        settings.indicator.kind = .none
        let appearance = resolve(.waitingForPermission, settings: settings)
        XCTAssertEqual(appearance.trigger, .permission, "the state is still known")
        XCTAssertFalse(appearance.isMarked, "but nothing is drawn")
    }

    // MARK: - Phase

    func testCurvesAndStopAfter() {
        let epoch = AttentionPhase.sharedEpoch
        func phase(_ t: Double, _ curve: AttentionCurve) -> Double {
            AttentionPhase.value(at: epoch.addingTimeInterval(t), epoch: epoch, period: 2, curve: curve)
        }
        XCTAssertEqual(phase(0, .easeInOut), 0, accuracy: 0.0001)
        XCTAssertEqual(phase(1, .easeInOut), 1, accuracy: 0.0001)
        XCTAssertEqual(phase(0.5, .linear), 0.5, accuracy: 0.0001)
        XCTAssertEqual(phase(1.5, .linear), 0.5, accuracy: 0.0001)
        XCTAssertEqual(phase(0.2, .step), 1)
        XCTAssertEqual(phase(1.2, .step), 0)
        XCTAssertEqual(AttentionPhase.frameInterval(period: 2, curve: .step), 1, "a blink redraws twice a cycle")

        XCTAssertFalse(AttentionPhase.holdsSolid(elapsed: 1_000, stopAfter: .never, period: 2))
        XCTAssertFalse(AttentionPhase.holdsSolid(elapsed: 5, stopAfter: .cycles(3), period: 2))
        XCTAssertTrue(AttentionPhase.holdsSolid(elapsed: 6, stopAfter: .cycles(3), period: 2))
        XCTAssertTrue(AttentionPhase.holdsSolid(elapsed: 30, stopAfter: .seconds(30), period: 2))
    }

    func testSynchronisedRowsShareAPhase() {
        let now = Date()
        let a = AttentionPhase.value(at: now, epoch: AttentionPhase.sharedEpoch, period: 3, curve: .easeInOut)
        let b = AttentionPhase.value(at: now, epoch: AttentionPhase.sharedEpoch, period: 3, curve: .easeInOut)
        XCTAssertEqual(a, b)
    }
}

/// The list-level decision about which marked rows may move.
final class AttentionBudgetTests: XCTestCase {
    private let base = Date(timeIntervalSinceReferenceDate: 1_000)

    func testHighestPriorityThenMostRecentWin() {
        let permission = UUID(), oldInput = UUID(), newInput = UUID(), turn = UUID()
        let candidates: [AttentionBudget.Candidate] = [
            .init(id: oldInput, priority: 40, occurredAt: base),
            .init(id: turn, priority: 30, occurredAt: base.addingTimeInterval(100)),
            .init(id: newInput, priority: 40, occurredAt: base.addingTimeInterval(50)),
            .init(id: permission, priority: 60, occurredAt: base),
        ]
        XCTAssertEqual(AttentionBudget.animating(candidates, limit: 2), [permission, newInput])
        XCTAssertEqual(AttentionBudget.animating(candidates, limit: 1), [permission])
        XCTAssertEqual(AttentionBudget.animating(candidates, limit: 0).count, 4, "0 is no limit")
    }

    func testTheAnswerDoesNotDependOnInputOrder() {
        let candidates = (0..<20).map {
            AttentionBudget.Candidate(id: UUID(), priority: $0 % 3, occurredAt: base.addingTimeInterval(Double($0 % 5)))
        }
        XCTAssertEqual(
            AttentionBudget.animating(candidates, limit: 7),
            AttentionBudget.animating(candidates.reversed(), limit: 7)
        )
    }
}
