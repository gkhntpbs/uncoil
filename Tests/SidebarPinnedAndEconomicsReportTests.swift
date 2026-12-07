import XCTest
@testable import Uncoil

final class SidebarPinnedPrefsTests: XCTestCase {
    func testDefaultsHideSearchAndPinEconomicsAndExtensions() {
        let prefs = SidebarPinnedPrefs.default
        XCTAssertFalse(prefs.showsSearch)
        XCTAssertEqual(prefs.pages, [.economics, .extensions])
        XCTAssertTrue(prefs.unpinned.isEmpty)
    }

    func testRemoveAddAndMove() {
        let removed = SidebarPinnedPrefs.default.removing(.economics)
        XCTAssertEqual(removed.pages, [.extensions])
        XCTAssertEqual(removed.unpinned, [.economics])
        XCTAssertEqual(removed.adding(.economics).pages, [.extensions, .economics])
        XCTAssertEqual(removed.adding(.extensions).pages, [.extensions], "no duplicates")
        XCTAssertEqual(SidebarPinnedPrefs.default.moving(.extensions, to: 0).pages, [.extensions, .economics])
        XCTAssertEqual(SidebarPinnedPrefs.default.moving(.economics, to: 99).pages, [.extensions, .economics])
    }

    func testEmptyPinsAreAllowed() {
        let empty = SidebarPinnedPrefs(showsSearch: false, pages: [])
        XCTAssertTrue(empty.pages.isEmpty)
        XCTAssertEqual(empty.unpinned, SidebarPinnedPrefs.Page.allCases)
    }

    func testDecodingSkipsUnknownAndDuplicatePagesAndKeepsAnEmptyList() throws {
        let json = #"{"showsSearch":true,"pages":["extensions","future-page","extensions","economics"]}"#
        let decoded = try JSONDecoder().decode(SidebarPinnedPrefs.self, from: Data(json.utf8))
        XCTAssertTrue(decoded.showsSearch)
        XCTAssertEqual(decoded.pages, [.extensions, .economics])

        let empty = try JSONDecoder().decode(SidebarPinnedPrefs.self, from: Data(#"{"pages":[]}"#.utf8))
        XCTAssertEqual(empty.pages, [])
        let missing = try JSONDecoder().decode(SidebarPinnedPrefs.self, from: Data("{}".utf8))
        XCTAssertEqual(missing, .default)
    }

    func testRoundTrip() throws {
        let prefs = SidebarPinnedPrefs(showsSearch: true, pages: [.extensions])
        let data = try JSONEncoder().encode(prefs)
        XCTAssertEqual(try JSONDecoder().decode(SidebarPinnedPrefs.self, from: data), prefs)
    }
}

final class EconomicsReportTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let a = UUID()
    private let b = UUID()

    private func agent(_ project: UUID, _ provider: AgentProvider, _ start: TimeInterval, _ end: TimeInterval, state: String = "running") -> ActivitySpan {
        ActivitySpan(
            actor: .agent, projectID: project, provider: provider, state: state,
            start: t0.addingTimeInterval(start), end: t0.addingTimeInterval(end)
        )
    }

    func testProjectsAreOrderedByWeightAndProvidersByAgentHours() {
        let activity = EconomicsActivity(
            spans: [
                agent(a, .claude, 0, 600),
                agent(b, .codex, 0, 3_600),
                agent(b, .claude, 0, 1_800),
            ],
            signals: []
        )
        let range = DateInterval(start: t0, duration: 7_200)
        let report = EconomicsReport.build(activity, range: range)
        XCTAssertEqual(report.projects.map(\.projectID), [b, a])
        XCTAssertEqual(report.projects.first?.summary.agentActiveWall, 3_600)
        XCTAssertEqual(report.projects.first?.summary.agentActiveSum, 5_400)
        XCTAssertEqual(report.providers.map(\.provider), [.codex, .claude])
        XCTAssertEqual(report.providers.map(\.active), [3_600, 2_400])
        XCTAssertFalse(report.isEmpty)
    }

    func testHumanSignalsCountTowardTheirProject() {
        let activity = EconomicsActivity(
            spans: [],
            signals: [HumanSignal(at: t0, kind: .prompt, projectID: a)]
        )
        let report = EconomicsReport.build(activity, range: DateInterval(start: t0, duration: 3_600))
        XCTAssertEqual(report.projects.map(\.projectID), [a])
        XCTAssertEqual(report.total.human, ActivityPolicy.standard.idleWindow)
    }

    func testNothingRecordedIsEmpty() {
        let report = EconomicsReport.build(EconomicsActivity(), range: DateInterval(start: t0, duration: 60))
        XCTAssertTrue(report.isEmpty)
        XCTAssertTrue(report.projects.isEmpty)
        XCTAssertTrue(report.providers.isEmpty)
    }

    func testSpansOutsideTheRangeAreClipped() {
        let activity = EconomicsActivity(spans: [agent(a, .claude, -3_600, 600)], signals: [])
        let report = EconomicsReport.build(activity, range: DateInterval(start: t0, duration: 3_600))
        XCTAssertEqual(report.total.agentActiveWall, 600)
    }

    func testDurationFormatting() {
        XCTAssertEqual(EconomicsFormat.duration(0), "0m")
        XCTAssertEqual(EconomicsFormat.duration(-5), "0m")
        XCTAssertEqual(EconomicsFormat.duration(45 * 60), "45m")
        XCTAssertEqual(EconomicsFormat.duration(3 * 3_600 + 12 * 60), "3h 12m")
        XCTAssertEqual(EconomicsFormat.duration(2 * 3_600), "2h")
        XCTAssertEqual(EconomicsFormat.duration(12 * 3_600 + 30 * 60), "12h")
    }

    func testRangesEndAtNow() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let today = EconomicsRange.today.interval(endingAt: t0, calendar: calendar)
        XCTAssertEqual(today.end, t0)
        XCTAssertEqual(today.start, calendar.startOfDay(for: t0))
        XCTAssertEqual(EconomicsRange.week.interval(endingAt: t0, calendar: calendar).duration, 7 * 86_400)
    }

    func testFixtureProducesAPopulatedReport() {
        let activity = EconomicsFixture.activity(now: t0, projectIDs: [a, b])
        let report = EconomicsReport.build(activity, range: EconomicsRange.week.interval(endingAt: t0))
        XCTAssertEqual(Set(report.projects.map(\.projectID)), [a, b])
        XCTAssertGreaterThan(report.total.human, 0)
        XCTAssertGreaterThan(report.total.agentWaiting, 0)
    }
}

final class RunButtonPhaseTests: XCTestCase {
    func testPhaseFollowsStatus() {
        XCTAssertEqual(RunButtonPhase(.idle), .ready)
        XCTAssertEqual(RunButtonPhase(.starting), .starting)
        XCTAssertEqual(RunButtonPhase(.running), .running)
        XCTAssertEqual(RunButtonPhase(.failed), .failed(exitCode: nil))
        XCTAssertEqual(RunButtonPhase(.exited(0)), .ready, "a clean exit is ready to run again")
        XCTAssertEqual(RunButtonPhase(.exited(2)), .failed(exitCode: 2))
    }

    func testGlyphsAndActivity() {
        XCTAssertEqual(RunButtonPhase.ready.iconName, "player-play")
        XCTAssertEqual(RunButtonPhase.running.iconName, "player-stop")
        XCTAssertEqual(RunButtonPhase.failed(exitCode: 1).iconName, "alert-circle")
        XCTAssertTrue(RunButtonPhase.starting.isActive)
        XCTAssertTrue(RunButtonPhase.running.isActive)
        XCTAssertFalse(RunButtonPhase.failed(exitCode: nil).isActive)
        XCTAssertTrue(RunButtonPhase.failed(exitCode: nil).isFailed)
        XCTAssertFalse(RunButtonPhase.ready.isFailed)
    }

    func testHelpSaysWhatAClickDoes() {
        XCTAssertTrue(RunButtonPhase.running.help("dev").contains("stop"))
        XCTAssertTrue(RunButtonPhase.failed(exitCode: 3).help("dev").contains("3"))
        XCTAssertTrue(RunButtonPhase.failed(exitCode: nil).help("dev").contains("log"))
    }
}
