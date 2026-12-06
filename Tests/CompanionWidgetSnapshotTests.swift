import XCTest
@testable import Uncoil

// The watch's complications: what reaches the App Group (and what never
// does), how the timeline ages by itself, when the app may reload it, and
// the file the widget reads.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

final class CompanionWidgetSnapshotTests: XCTestCase {
    private func account(_ id: String, provider: String = "claude", name: String? = "Work", used: Double,
                         resets: Date? = nil, reached: Bool = false) -> CompanionUsageAccount {
        CompanionUsageAccount(id: id, provider: provider, providerName: provider.capitalized, accountName: name, plan: "Max",
                              windows: [CompanionUsageWindow(kind: .session, title: "Session", usedPercent: used, resetsAt: resets),
                                        CompanionUsageWindow(kind: .weekly, title: "Week", usedPercent: used / 2)],
                              limitReached: reached, updatedAt: t0)
    }

    private func build(hideNames: Bool = false, hidden: Set<String> = []) -> CompanionWidgetSnapshot {
        let usage = CompanionUsageReport(generatedAt: t0, accounts: [
            account("a", used: 38, resets: t0.addingTimeInterval(3600)),
            account("b", provider: "codex", name: "Home", used: 90),
            account("c", name: "Secret", used: 10),
        ])
        let status = CompanionStatus(macName: "Studio", serverTime: t0, attention: [
            CompanionAttentionItem(sessionID: "s1", kind: .permission, projectName: "uncoil", sessionTitle: "Release"),
            CompanionAttentionItem(sessionID: "s2", kind: .input, projectName: "api", sessionTitle: "Tests"),
            CompanionAttentionItem(sessionID: "s3", kind: .input),
        ], capabilities: [], doneSessionIDs: ["s3"])
        return CompanionWidgetSnapshotBuilder.build(usage: usage, status: status,
                                                    layout: CompanionWatchHomeLayout(hiddenAccountIDs: hidden),
                                                    hideNames: hideNames, macReachable: true, now: t0)
    }

    func testHiddenAccountsAndTitlesNeverReachTheFile() throws {
        let snapshot = build(hidden: ["c"])
        XCTAssertEqual(snapshot.accounts.map(\.id), ["a", "b"])
        let text = String(decoding: try XCTUnwrap(snapshot.encoded()), as: UTF8.self)
        XCTAssertFalse(text.contains("Secret"), "a hidden account is not in the container at all")
        for title in ["uncoil", "Release", "api", "Tests"] { XCTAssertFalse(text.contains(title), "\(title) leaked") }
        XCTAssertEqual(snapshot.attention, CompanionWidgetSnapshot.Counts(permission: 1, input: 1, done: 1))
        XCTAssertEqual(snapshot.accounts.first?.label, "Claude · Work", "names are shown by default (D5)")
        XCTAssertEqual(snapshot.accounts.first?.remainingPercent, 62)
    }

    func testHideNamesWritesProviderNamesOnly() throws {
        let snapshot = build(hideNames: true)
        XCTAssertEqual(snapshot.accounts.map(\.label), ["Claude", "Codex", "Claude"])
        let text = String(decoding: try XCTUnwrap(snapshot.encoded()), as: UTF8.self)
        for name in ["Work", "Home", "Secret", "Max"] { XCTAssertFalse(text.contains(name), "\(name) leaked") }
    }

    func testTheMostConstrainedAccountIsTheDefaultAndAChoiceSticks() {
        let snapshot = build()
        XCTAssertEqual(snapshot.ring(for: nil)?.id, "b", "10 % left")
        XCTAssertEqual(snapshot.ring(for: "a")?.id, "a")
        XCTAssertEqual(snapshot.ring(for: "gone")?.id, "b", "a removed account falls back")
        var reached = snapshot
        reached.accounts[0].limitReached = true
        XCTAssertEqual(reached.ring(for: nil)?.id, "a", "a reached limit outranks any percentage")
    }

    func testTheTimelineAgesByItself() {
        let snapshot = build()
        XCTAssertEqual(snapshot.timelineDates(now: t0), [
            t0,
            t0.addingTimeInterval(CompanionWidgetSnapshot.agingAfter),
            t0.addingTimeInterval(3600),
            t0.addingTimeInterval(CompanionWidgetSnapshot.staleAfter),
        ])
        XCTAssertEqual(snapshot.freshness(at: t0.addingTimeInterval(20 * 60)), .fresh)
        XCTAssertEqual(snapshot.freshness(at: t0.addingTimeInterval(20 * 60 + 1)), .aging)
        XCTAssertEqual(snapshot.freshness(at: t0.addingTimeInterval(2 * 3600 + 1)), .stale)
        XCTAssertEqual(snapshot.timelineDates(now: t0.addingTimeInterval(3 * 3600)), [t0.addingTimeInterval(3 * 3600)])
    }

    func testRelevance() {
        let snapshot = build()
        XCTAssertEqual(snapshot.relevanceScore(for: nil, at: t0), 100, "a permission waits")
        var calm = snapshot
        calm.attention = CompanionWidgetSnapshot.Counts()
        XCTAssertEqual(calm.relevanceScore(for: "b", at: t0), 70, "under 15 % left")
        XCTAssertEqual(calm.relevanceScore(for: "a", at: t0), 10)
        XCTAssertEqual(calm.relevanceScore(for: "b", at: t0.addingTimeInterval(3 * 3600)), 0, "stale figures are not pushed")
    }

    func testTheFileIsReplacedWhole() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(CompanionWidgetSnapshot.fileName)
        let first = build()
        try first.write(to: url)
        XCTAssertEqual(CompanionWidgetSnapshot.read(from: url), first)
        let second = build(hideNames: true)
        try second.write(to: url)
        XCTAssertEqual(CompanionWidgetSnapshot.read(from: url), second)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [CompanionWidgetSnapshot.fileName],
                       "no temporary file left behind")
        try Data("{\"schema\":99}".utf8).write(to: url)
        XCTAssertNil(CompanionWidgetSnapshot.read(from: url), "another schema is not guessed at")
    }
}

final class CompanionWidgetReloadPolicyTests: XCTestCase {
    private func snapshot(_ left: Int, waiting: Int = 0, at date: Date) -> CompanionWidgetSnapshot {
        CompanionWidgetSnapshot(generatedAt: date, macReachable: true,
                                accounts: [CompanionWidgetSnapshot.Ring(id: "a", label: "Claude", provider: "claude",
                                                                         providerName: "Claude", remainingPercent: left,
                                                                         resetsAt: nil, limitReached: false, stale: false)],
                                attention: CompanionWidgetSnapshot.Counts(permission: 0, input: waiting, done: 0))
    }

    func testOnlyAChangeReloads() {
        var policy = CompanionWidgetReloadPolicy()
        XCTAssertTrue(policy.shouldReload(snapshot(50, at: t0), appActive: false, now: t0))
        XCTAssertFalse(policy.shouldReload(snapshot(50, at: t0.addingTimeInterval(60)), appActive: false,
                                           now: t0.addingTimeInterval(60)), "same drawing")
        XCTAssertFalse(policy.shouldReload(snapshot(49, at: t0.addingTimeInterval(120)), appActive: false,
                                           now: t0.addingTimeInterval(120)), "changed, but within 15 minutes")
        XCTAssertTrue(policy.shouldReload(snapshot(49, waiting: 1, at: t0.addingTimeInterval(180)), appActive: false,
                                          now: t0.addingTimeInterval(180)), "something started waiting: an extra reload")
        XCTAssertTrue(policy.shouldReload(snapshot(48, waiting: 1, at: t0.addingTimeInterval(240)), appActive: true,
                                          now: t0.addingTimeInterval(240)), "on screen, a minute apart")
        XCTAssertTrue(policy.shouldReload(snapshot(48, waiting: 1, at: t0.addingTimeInterval(15 * 60 + 240)), appActive: true,
                                          now: t0.addingTimeInterval(15 * 60 + 240)),
                      "unchanged, but the figures would start to read as old")
    }

    func testABusyDayStaysInsideTheBudget() {
        var policy = CompanionWidgetReloadPolicy()
        var counted = 0
        // A change every minute for 24 hours with the app off screen, and
        // something starting or stopping to wait every ten minutes.
        for minute in 0..<(24 * 60) {
            let now = t0.addingTimeInterval(TimeInterval(minute * 60))
            let waiting = (minute / 10) % 2
            if policy.shouldReload(snapshot(minute % 100, waiting: waiting, at: now), appActive: false, now: now) { counted += 1 }
        }
        XCTAssertLessThanOrEqual(counted, CompanionWidgetReloadPolicy.dailyCap)
        XCTAssertGreaterThan(counted, 40, "and still follows the day")
    }
}
