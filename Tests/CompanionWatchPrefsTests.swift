import XCTest
@testable import Uncoil

// The watch's own preferences and bookkeeping (`Shared/CompanionWatchPrefs.swift`,
// compiled into the watch app too): which accounts the home screen shows, the
// queue of full-screen alerts, the connection log, and when to ask watchOS for
// background time. Then the logging both ends of a connection now do — the
// link's lines on the watch and the bridge's in the Mac's `companion.log` —
// and a link that ended without a pairing starting again when woken.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func account(_ id: String, provider: String = "claude") -> CompanionUsageAccount {
    CompanionUsageAccount(id: id, provider: provider, providerName: provider.capitalized,
                          windows: [], limitReached: false, stale: false, updatedAt: t0,
                          unavailable: nil, bestEffort: false)
}

private func report(_ ids: [String]) -> CompanionUsageReport {
    CompanionUsageReport(generatedAt: t0, accounts: ids.map { account($0) })
}

private func event(_ id: String, at offset: TimeInterval, kind: CompanionEventKind = .turnDone) -> CompanionEvent {
    CompanionEvent(id: id, ts: t0.addingTimeInterval(offset), kind: kind, projectName: "p", sessionTitle: "s", sessionID: "S-\(id)")
}

// MARK: - Home layout

final class CompanionWatchHomeLayoutTests: XCTestCase {
    func testHiddenAccountsAreLeftOutInTheMacsOrder() {
        var layout = CompanionWatchHomeLayout()
        layout.setVisible("b", false)
        let shown = layout.visibleAccounts(report(["a", "b", "c"]).accounts).map(\.id)
        XCTAssertEqual(shown, ["a", "c"])
        layout.setVisible("b", true)
        XCTAssertEqual(layout.visibleAccounts(report(["a", "b", "c"]).accounts).map(\.id), ["a", "b", "c"])
    }

    func testAnAccountTheMacStartsReportingLaterIsShown() {
        var layout = CompanionWatchHomeLayout()
        layout.setVisible("a", false)
        XCTAssertEqual(layout.visibleAccounts(report(["a", "new"]).accounts).map(\.id), ["new"])
        XCTAssertTrue(layout.isVisible("new"))
    }

    func testUsageContentSaysWhetherThereIsNothingOrEverythingIsHidden() {
        var layout = CompanionWatchHomeLayout()
        XCTAssertEqual(layout.usageContent(nil), .noFigures)
        XCTAssertEqual(layout.usageContent(report([])), .noFigures)
        layout.setVisible("a", false)
        layout.setVisible("b", false)
        XCTAssertEqual(layout.usageContent(report(["a", "b"])), .allHidden(count: 2))
        XCTAssertEqual(layout.usageContent(report(["a", "b", "c"])), .accounts([account("c")]))
    }

    func testPruningForgetsAccountsNoLongerReportedButNotOnAnEmptyReport() {
        var layout = CompanionWatchHomeLayout(hiddenAccountIDs: ["a", "gone"])
        layout.prune(keeping: [])
        XCTAssertEqual(layout.hiddenAccountIDs, ["a", "gone"], "an empty report is a Mac that read nothing yet")
        layout.prune(keeping: report(["a", "b"]).accounts)
        XCTAssertEqual(layout.hiddenAccountIDs, ["a"])
    }

    func testTheLayoutIsKeptAndAnOlderOneStillLoads() throws {
        let suite = "uncoil.tests.layout.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CompanionWatchHomeLayoutStore(key: "layout", defaults: defaults)
        XCTAssertEqual(store.load(), CompanionWatchHomeLayout(), "nothing saved: everything shown")

        let saved = CompanionWatchHomeLayout(hiddenAccountIDs: ["codex.b"], showAttention: false, showLatestEvent: true)
        store.save(saved)
        XCTAssertEqual(store.load(), saved)

        // A layout from a build that only knew the hidden accounts.
        defaults.set(Data(#"{"hiddenAccountIDs":["x"]}"#.utf8), forKey: "layout")
        XCTAssertEqual(store.load(), CompanionWatchHomeLayout(hiddenAccountIDs: ["x"]))
        defaults.set(Data("not json".utf8), forKey: "layout")
        XCTAssertEqual(store.load(), CompanionWatchHomeLayout())
    }
}

// MARK: - Alerts

final class CompanionAlertQueueTests: XCTestCase {
    func testTheNewestIsOnTopAndTheRestAreCounted() {
        var queue = CompanionAlertQueue()
        XCTAssertNil(queue.current)
        queue.push(event("1", at: 0))
        queue.push(event("3", at: 20))
        queue.push(event("2", at: 10))
        XCTAssertEqual(queue.current?.id, "3")
        XCTAssertEqual(queue.moreCount, 2)

        queue.dismissCurrent()
        XCTAssertEqual(queue.current?.id, "2", "the next newest comes up")
        XCTAssertEqual(queue.moreCount, 1)
        queue.dismissCurrent()
        queue.dismissCurrent()
        XCTAssertTrue(queue.isEmpty)
        queue.dismissCurrent()
        XCTAssertTrue(queue.isEmpty)
    }

    func testAReplayedEventIsNotQueuedTwice() {
        var queue = CompanionAlertQueue()
        queue.push(event("1", at: 0))
        queue.push(event("1", at: 0))
        XCTAssertEqual(queue.events.count, 1)
    }

    func testALongBacklogIsBoundedKeepingTheNewest() {
        var queue = CompanionAlertQueue()
        for index in 0..<(CompanionAlertQueue.capacity + 5) {
            queue.push(event("\(index)", at: TimeInterval(index)))
        }
        XCTAssertEqual(queue.events.count, CompanionAlertQueue.capacity)
        XCTAssertEqual(queue.current?.id, "\(CompanionAlertQueue.capacity + 4)")
        XCTAssertEqual(queue.events.first?.id, "5", "the oldest went")
        queue.remove(id: queue.current!.id)
        XCTAssertEqual(queue.events.count, CompanionAlertQueue.capacity - 1)
        queue.removeAll()
        XCTAssertTrue(queue.isEmpty)
    }
}

// MARK: - Connection log

final class CompanionConnectionLogTests: XCTestCase {
    func testTheLogIsBoundedAndReadNewestFirst() {
        var log = CompanionConnectionLog()
        for index in 0..<(CompanionConnectionLog.capacity + 10) {
            log.append("line \(index)", at: t0.addingTimeInterval(TimeInterval(index)))
        }
        XCTAssertEqual(log.entries.count, CompanionConnectionLog.capacity)
        XCTAssertEqual(log.entries.first?.text, "line 10")
        XCTAssertEqual(log.newestFirst.first?.text, "line \(CompanionConnectionLog.capacity + 9)")
        log.removeAll()
        XCTAssertTrue(log.entries.isEmpty)
    }

    func testCredentialsThatSlipIntoALineAreCutAndLongLinesShortened() {
        XCTAssertEqual(CompanionConnectionLog.clean("failed\nAuthorization: Bearer abc"), "failed [redacted]")
        XCTAssertEqual(CompanionConnectionLog.clean("header \(CompanionSigning.signatureHeader): xyz"), "header [redacted]")
        let long = CompanionConnectionLog.clean(String(repeating: "x", count: 1000))
        XCTAssertEqual(long.count, CompanionConnectionLog.maxLineLength)
        XCTAssertTrue(long.hasSuffix("…"))
        XCTAssertEqual(CompanionConnectionLog.clean("stream open at 192.168.1.20:7860"), "stream open at 192.168.1.20:7860")
    }

    func testTheLogSurvivesARelaunch() throws {
        var log = CompanionConnectionLog()
        log.append("app launched", at: t0)
        let decoded = try JSONDecoder().decode(CompanionConnectionLog.self, from: JSONEncoder().encode(log))
        XCTAssertEqual(decoded, log)
    }
}

// MARK: - Background time

final class CompanionBackgroundRuntimePlannerTests: XCTestCase {
    private func decide(enabled: Bool = true, paired: Bool = true, active: Bool = true,
                        running: Bool = false, left: TimeInterval? = nil) -> CompanionBackgroundRuntimePlanner.Action {
        CompanionBackgroundRuntimePlanner.decide(
            enabled: enabled, paired: paired, active: active, running: running,
            expiresAt: left.map { t0.addingTimeInterval($0) }, now: t0
        )
    }

    func testStartsWhenActiveAndNothingRuns() {
        XCTAssertEqual(decide(), .start)
    }

    func testWaitsForTheAppToBeActiveToStart() {
        XCTAssertEqual(decide(active: false), .keep, "watchOS starts a session only for an active app")
    }

    func testAFreshSessionIsKeptAndAnOldOneRenewed() {
        XCTAssertEqual(decide(running: true, left: 55 * 60), .keep)
        XCTAssertEqual(decide(running: true, left: 10 * 60), .renew)
        XCTAssertEqual(decide(active: false, running: true, left: 10 * 60), .keep, "renewing needs an active app too")
    }

    func testSwitchedOffOrUnpairedEndsARunningSession() {
        XCTAssertEqual(decide(enabled: false, running: true, left: 50 * 60), .stop)
        XCTAssertEqual(decide(paired: false, active: false, running: true, left: 50 * 60), .stop)
        XCTAssertEqual(decide(enabled: false), .keep)
    }
}

// MARK: - Logging on the Mac

@MainActor
private final class FakeStream: CompanionStreamClient {
    var closed = false
    func write(_ data: Data) {}
    func close() { closed = true }
}

@MainActor
final class CompanionBridgeLogTests: XCTestCase {
    private func pairedBridge() throws -> (CompanionBridge, CompanionPairResponse, () -> [String]) {
        var lines: [String] = []
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        var now = t0
        bridge.clock = { now }
        bridge.log = { lines.append($0) }
        bridge.openPairing()
        let body = try JSONSerialization.data(withJSONObject: ["code": bridge.pairing.code!, "deviceName": "Wrist", "deviceKind": "watch"])
        guard case .respond(let answer) = bridge.route(CompanionHTTPRequest(method: "POST", path: "/v1/pair", headers: [:], body: body), remote: "a")
        else { throw XCTSkip("no answer") }
        let paired = try CompanionWire.makeDecoder().decode(CompanionPairResponse.self, from: answer.body)
        now = t0.addingTimeInterval(30)
        return (bridge, paired, { lines })
    }

    func testStreamsOpeningAndClosingAreLoggedPerDeviceWithTheReason() throws {
        let (bridge, paired, lines) = try pairedBridge()
        let id = try XCTUnwrap(UUID(uuidString: paired.deviceID))
        let first = FakeStream()
        bridge.attach(first, deviceID: id, lastEventID: nil, kind: CompanionWire.clientWatch)
        XCTAssertTrue(lines().last?.hasPrefix("stream open: Wrist (\(paired.deviceID.prefix(8)))") == true, "\(lines())")

        // The watch reconnects while its old stream is still half-open here.
        let second = FakeStream()
        bridge.attach(second, deviceID: id, lastEventID: "x.1", kind: CompanionWire.clientWatch)
        XCTAssertTrue(first.closed)
        XCTAssertTrue(lines().contains { $0.contains("stream closed") && $0.contains("replaced by a new stream") })
        XCTAssertTrue(lines().last?.contains("resuming") == true)

        bridge.detach(second, reason: "the device closed the connection")
        XCTAssertTrue(lines().last?.contains("the device closed the connection") == true)
        let count = lines().count
        bridge.detach(second, reason: "again")
        XCTAssertEqual(lines().count, count, "a stream is logged closed once")

        for line in lines() {
            XCTAssertFalse(line.contains(paired.token), "a token never reaches the log")
        }
    }

    func testRefusedSignedRequestsAreLoggedOnceAMinuteAndProbesNotAtAll() throws {
        let (bridge, paired, lines) = try pairedBridge()
        // The probe every reconnect sends: no credential at all.
        _ = bridge.route(CompanionHTTPRequest(method: "GET", path: "/v1/status", headers: [:], body: Data()), remote: "a")
        let before = lines().count

        // Signed with the wrong token: what a watch paired with another Mac,
        // or one this Mac revoked, sends.
        var bad = URLRequest(url: URL(string: "http://127.0.0.1:7860/v1/events")!)
        CompanionBridgeClient.sign(&bad, credential: CompanionCredential(deviceID: paired.deviceID, token: "wrong-token"), now: t0)
        let headers = Dictionary(uniqueKeysWithValues: (bad.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) })
        let request = CompanionHTTPRequest(method: "GET", path: "/v1/events", headers: headers, body: Data())
        _ = bridge.route(request, remote: "a")
        _ = bridge.route(request, remote: "a")
        let refused = lines().dropFirst(before)
        XCTAssertEqual(refused.count, 1, "\(Array(refused))")
        XCTAssertTrue(refused.first?.contains("refused GET /v1/events from Wrist") == true, "\(Array(refused))")
        for line in lines() {
            XCTAssertFalse(line.contains("wrong-token"))
            if let signature = headers[CompanionSigning.signatureHeader.lowercased()] {
                XCTAssertFalse(line.contains(signature), "a signature never reaches the log")
            }
        }
    }
}

// MARK: - The link: its log, and waking a loop that ended

@MainActor
private final class MemoryStorage {
    var pairing: CompanionPairedMac?
    var token: String?
    var storage: CompanionLinkStorage {
        CompanionLinkStorage(
            loadPairing: { [unowned self] in pairing },
            savePairing: { [unowned self] in pairing = $0 },
            readToken: { [unowned self] in token }
        )
    }
}

@MainActor
final class CompanionLinkLogTests: XCTestCase {
    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// The token could not be read when the loop first ran — the Keychain is
    /// locked until the first unlock after a restart. The loop ended as
    /// "unpaired"; bringing the app to the front must try again, not leave it
    /// stuck there until the app is relaunched.
    func testALoopThatEndedWithoutATokenStartsAgainWhenWoken() async throws {
        let store = MemoryStorage()
        store.pairing = CompanionPairedMac(macID: "M", deviceID: UUID().uuidString, macName: "Mac",
                                           lastHost: "127.0.0.1", lastPort: 1, localHostName: nil)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let link = CompanionLink(clientKind: CompanionWire.clientWatch, storage: store.storage,
                                 session: session, portRange: 1...1)
        var lines: [String] = []
        link.onLog = { lines.append($0) }
        link.start()
        defer { link.stop() }
        try await waitUntil { link.state == .unpaired }
        XCTAssertTrue(lines.contains("no pairing or token; stopped"))

        store.token = "now-readable"
        link.wakeOrRefresh()
        try await waitUntil { if case .waiting = link.state { return true }; return false }
        XCTAssertTrue(lines.contains { $0.hasPrefix("Mac not found") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("retry in 2 s") }, "\(lines)")
        XCTAssertFalse(lines.contains { $0.contains("now-readable") }, "a token never reaches the log")
    }

    /// Over loopback against the real bridge: both ends log the stream
    /// opening, and the Mac going away is logged on the watch with the retry.
    func testBothEndsLogTheStream() async throws {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        var macLines: [String] = []
        bridge.log = { macLines.append($0) }
        bridge.start(ports: [0], loopbackOnly: true, advertise: false)
        defer { bridge.stop() }
        var port: UInt16?
        for _ in 0..<150 {
            port = bridge.port
            if port != nil { break }
            if case .failed(let reason) = bridge.runState { throw XCTSkip("listener could not start: \(reason)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let bridgePort = try XCTUnwrap(port)
        XCTAssertTrue(macLines.contains { $0.hasPrefix("bridge listening on port") }, "\(macLines)")

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        bridge.openPairing()
        let paired = try await CompanionBridgeClient.pair(host: "127.0.0.1", port: bridgePort, code: bridge.pairing.code!,
                                                          deviceName: "Wrist", kind: .watch, session: session)
        let store = MemoryStorage()
        store.token = paired.token
        store.pairing = CompanionPairedMac(macID: paired.macID, deviceID: paired.deviceID, macName: paired.macName,
                                           lastHost: "127.0.0.1", lastPort: bridgePort, localHostName: nil)
        let link = CompanionLink(clientKind: CompanionWire.clientWatch, storage: store.storage,
                                 session: session, portRange: bridgePort...bridgePort)
        var lines: [String] = []
        link.onLog = { lines.append($0) }
        link.start()
        defer { link.stop() }
        try await waitUntil { link.isConnected }
        XCTAssertTrue(lines.contains("stream open at 127.0.0.1:\(bridgePort)"), "\(lines)")
        try await waitUntil { macLines.contains { $0.hasPrefix("stream open: Wrist") } }

        bridge.stop()
        try await waitUntil { lines.contains { $0.hasPrefix("retry in") } }
        XCTAssertTrue(lines.contains { $0.hasPrefix("stream ended") || $0.hasPrefix("disconnected") }, "\(lines)")
        XCTAssertTrue(macLines.contains { $0.hasPrefix("bridge stopping; closing 1 stream(s)") }, "\(macLines)")
        for line in lines + macLines {
            XCTAssertFalse(line.contains(paired.token), "a token never reaches either log")
        }
    }
}

// MARK: - Background mode

final class CompanionBackgroundModeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func decide(_ mode: CompanionBackgroundMode = .smart, active: Bool = true, running: Bool = false,
                        left: TimeInterval? = nil, busyAgo: TimeInterval? = 60, unreachableFor: TimeInterval? = nil,
                        lowPower: Bool = false, battery: Double? = 0.8, paired: Bool = true)
        -> (action: CompanionBackgroundRuntimePlanner.Action, reason: String?) {
        CompanionBackgroundRuntimePlanner.decide(
            mode: mode, paired: paired, active: active, running: running,
            expiresAt: left.map { now.addingTimeInterval($0) }, now: now,
            macBusyAt: busyAgo.map { now.addingTimeInterval(-$0) },
            unreachableSince: unreachableFor.map { now.addingTimeInterval(-$0) },
            lowPower: lowPower, batteryLevel: battery)
    }

    func testSmartStartsAndRenewsOnlyWhileTheMacIsBusy() {
        XCTAssertEqual(decide().action, .start)
        XCTAssertEqual(decide(active: false).action, .keep, "starting needs the app on screen")
        XCTAssertEqual(decide(running: true, left: 30 * 60).action, .renew)
        XCTAssertEqual(decide(running: true, left: 50 * 60).action, .keep)
        XCTAssertEqual(decide(busyAgo: nil).action, .keep, "a wrist raise with the Mac idle starts nothing")
        XCTAssertEqual(decide(running: true, left: 30 * 60, busyAgo: 11 * 60).action, .stop,
                       "and never renews: idle for ten minutes ends it")
    }

    func testSmartStops() {
        XCTAssertEqual(decide(active: false, running: true, busyAgo: 10 * 60).reason, "the Mac is idle")
        XCTAssertEqual(decide(active: false, running: true, unreachableFor: 5 * 60).reason,
                       "the Mac has been unreachable for 5 minutes")
        XCTAssertEqual(decide(running: true, unreachableFor: 4 * 60).action, .keep)
        XCTAssertEqual(decide(active: false, running: true, lowPower: true).reason, "Low Power Mode")
        XCTAssertEqual(decide(active: false, running: true, battery: 0.19).reason, "battery under 20%")
        XCTAssertEqual(decide(running: true, battery: nil).action, .keep, "an unknown battery level is no reason")
        XCTAssertEqual(decide(lowPower: true).action, .keep, "nothing running, nothing to stop")
    }

    func testAlwaysIsTheEarlierBehaviourAndOffNeverRuns() {
        XCTAssertEqual(decide(.always, busyAgo: nil).action, .start, "Always does not care whether the Mac is busy")
        XCTAssertEqual(decide(.always, running: true, left: 30 * 60, busyAgo: nil, lowPower: true).action, .renew)
        XCTAssertEqual(decide(.always, active: false, running: true, paired: false).action, .stop)
        XCTAssertEqual(decide(.off).action, .keep)
        XCTAssertEqual(decide(.off, active: false, running: true).action, .stop)
    }

    func testTheOldSwitchMigrates() {
        XCTAssertEqual(CompanionBackgroundMode.migrated(fromStayConnected: nil), .smart)
        XCTAssertEqual(CompanionBackgroundMode.migrated(fromStayConnected: true), .smart)
        XCTAssertEqual(CompanionBackgroundMode.migrated(fromStayConnected: false), .off)
    }
}
