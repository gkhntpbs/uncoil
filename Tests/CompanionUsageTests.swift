import XCTest
@testable import Uncoil

// Usage on the watch: the mapping from the usage store to the wire, the
// authenticated route, the throttled `usage` events, and the wire itself —
// over loopback with the very client the watch runs.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func entry(_ snapshot: UsageSnapshot) -> UsageEntry {
    UsageEntry(snapshot: snapshot)
}

private func claudeSnapshot(
    account: UUID? = nil,
    session: Double = 30,
    weekly: Double = 60,
    updatedAt: Date = t0,
    stale: Bool = false
) -> UsageSnapshot {
    UsageSnapshot(
        provider: .claude,
        accountID: account,
        identity: UsageIdentity(email: "someone@example.com", plan: "Max", organization: "Acme Org"),
        primaryWindow: UsageWindow(id: "claude.five_hour", title: "Session limit", usedPercent: session,
                                   resetsAt: t0.addingTimeInterval(3600), windowMinutes: 300),
        secondaryWindow: UsageWindow(id: "claude.seven_day", title: "Weekly limit", usedPercent: weekly,
                                     resetsAt: t0.addingTimeInterval(3 * 86_400), windowMinutes: 10_080),
        extraWindows: [UsageWindow(id: "claude.seven_day_opus", title: "Weekly limit · Opus", usedPercent: 10, modelID: "opus")],
        source: .claudeOAuthAPI,
        updatedAt: updatedAt,
        stale: stale,
        error: stale ? "unauthorized: token secret-value" : nil
    )
}

final class CompanionUsageMappingTests: XCTestCase {
    func testWindowsKindsAndNoIdentityBeyondThePlan() throws {
        let work = UUID()
        let report = CompanionUsageMapper.report(
            entries: [UsageKey(provider: .claude, accountID: work): entry(claudeSnapshot(account: work, stale: true))],
            accountName: { _ in "Work" },
            redact: false,
            now: t0
        )
        XCTAssertEqual(report.generatedAt, t0)
        let account = try XCTUnwrap(report.accounts.first)
        XCTAssertEqual(account.id, "claude.\(work.uuidString)")
        XCTAssertEqual(account.provider, "claude")
        XCTAssertEqual(account.providerName, "Claude")
        XCTAssertEqual(account.accountName, "Work")
        XCTAssertEqual(account.displayName, "Claude · Work")
        XCTAssertEqual(account.plan, "Max")
        XCTAssertEqual(account.windows.map(\.kind), [.session, .weekly, .other])
        XCTAssertEqual(account.windows.map(\.title), ["Session limit", "Weekly limit", "Weekly limit · Opus"])
        XCTAssertEqual(account.window(.session)?.remainingPercent, 70)
        XCTAssertEqual(account.window(.session)?.resetsAt, t0.addingTimeInterval(3600))
        XCTAssertEqual(account.tightestWindow?.kind, .weekly)
        XCTAssertTrue(account.stale)
        XCTAssertEqual(account.updatedAt, t0)

        let json = String(decoding: try CompanionWire.makeEncoder().encode(report), as: UTF8.self)
        XCTAssertFalse(json.contains("example.com"), "no email leaves the Mac")
        XCTAssertFalse(json.contains("Acme"), "no organisation leaves the Mac")
        XCTAssertFalse(json.contains("secret-value"), "no refresh error text leaves the Mac")
        XCTAssertFalse(json.contains("oauth"), "no provenance leaves the Mac")
    }

    func testRedactionDropsNamesAndPlanButKeepsTheFigures() throws {
        let work = UUID()
        let report = CompanionUsageMapper.report(
            entries: [UsageKey(provider: .claude, accountID: work): entry(claudeSnapshot(account: work))],
            accountName: { _ in XCTFail("a redacted report does not look names up"); return "Work" },
            redact: true,
            now: t0
        )
        let account = try XCTUnwrap(report.accounts.first)
        XCTAssertNil(account.accountName)
        XCTAssertNil(account.plan)
        XCTAssertEqual(account.displayName, "Claude")
        XCTAssertEqual(account.windows.count, 3)
    }

    func testOrderUnavailableReasonsAndNonAgentsLeftOut() {
        let a = UUID(), b = UUID()
        let entries: [UsageKey: UsageEntry] = [
            UsageKey(provider: .codex, accountID: nil): entry(.unavailable(
                provider: .codex, reason: .credentialsRejected, source: .codexOAuthAPI, updatedAt: t0, error: "401 body")),
            UsageKey(provider: .claude, accountID: b): entry(claudeSnapshot(account: b)),
            UsageKey(provider: .claude, accountID: a): entry(claudeSnapshot(account: a)),
            UsageKey(provider: .antigravity, accountID: nil): entry(UsageSnapshot(
                provider: .antigravity,
                primaryWindow: UsageWindow(id: "agy", title: "Gemini 3 Pro quota", usedPercent: 100),
                limitReached: true, source: .antigravityCLIPanel, updatedAt: t0)),
            UsageKey(provider: .terminal, accountID: nil): entry(.unavailable(
                provider: .terminal, reason: .providerUnsupported, source: .cache, updatedAt: t0)),
            UsageKey(provider: .gemini, accountID: nil): UsageEntry(),
        ]
        let names = [a: "Alpha", b: "beta"]
        let report = CompanionUsageMapper.report(
            entries: entries, accountName: { $0.accountID.flatMap { names[$0] } }, redact: false, now: t0
        )
        XCTAssertEqual(report.accounts.map(\.displayName), ["Claude · Alpha", "Claude · beta", "Codex", "Antigravity"],
                       "provider order, then name; a terminal and an entry never read are left out")
        XCTAssertEqual(report.accounts[2].unavailable, .signInAgain)
        XCTAssertTrue(report.accounts[2].windows.isEmpty)
        XCTAssertTrue(report.accounts[3].limitReached)
        XCTAssertTrue(report.accounts[3].bestEffort)
        XCTAssertEqual(report.accounts[3].window(.session)?.remainingPercent, 0)

        XCTAssertEqual(CompanionUsageMapper.reason(.noCredentials), .notSignedIn)
        XCTAssertEqual(CompanionUsageMapper.reason(.planReportsNoQuota), .noLimits)
        XCTAssertEqual(CompanionUsageMapper.reason(.accountTierUnsupported), .notReported)
        XCTAssertEqual(CompanionUsageMapper.reason(.allStrategiesFailed), .unreadable)
        XCTAssertEqual(CompanionUsageMapper.reason(.workspaceTrustRequired), .needsApproval)
    }

    func testTheDefaultAccountReadBothWaysIsReportedOnceNewestFirst() throws {
        let profile = UUID()
        let entries: [UsageKey: UsageEntry] = [
            UsageKey(provider: .claude, accountID: nil): entry(claudeSnapshot(session: 10, updatedAt: t0)),
            UsageKey(provider: .claude, accountID: profile): entry(claudeSnapshot(account: profile, session: 50,
                                                                                    updatedAt: t0.addingTimeInterval(60))),
        ]
        let report = CompanionUsageMapper.report(
            entries: entries,
            canonical: { $0.accountID == nil ? UsageKey(provider: $0.provider, accountID: profile) : $0 },
            accountName: { _ in nil },
            redact: false,
            now: t0
        )
        XCTAssertEqual(report.accounts.count, 1)
        XCTAssertEqual(try XCTUnwrap(report.accounts.first?.window(.session)).usedPercent, 50)
    }

    func testWindowsAreCappedAndNamesBounded() throws {
        var snapshot = claudeSnapshot()
        snapshot.extraWindows = (0..<6).map { UsageWindow(id: "m\($0)", title: "Model \($0) quota", usedPercent: 5) }
        let account = CompanionUsageMapper.account(
            key: UsageKey(provider: .claude, accountID: nil), snapshot: snapshot,
            name: nil, redact: false
        )
        XCTAssertEqual(account.windows.count, CompanionUsageMapper.maxWindows)
        let long = CompanionUsageMapper.report(
            entries: [UsageKey(provider: .claude, accountID: nil): entry(snapshot)],
            accountName: { _ in String(repeating: "x", count: 90) + "\nsecond line" },
            redact: false, now: t0
        )
        let name = try XCTUnwrap(long.accounts.first?.accountName)
        XCTAssertEqual(name.count, 40)
        XCTAssertFalse(name.contains("second"))
    }

    func testUnseenDoneComesFromTheLedger() {
        let done = UUID(), seen = UUID(), asking = UUID()
        var ledger = AttentionLedger()
        ledger.occur(done, trigger: .turnDone, unread: true, at: t0)
        ledger.occur(seen, trigger: .turnDone, unread: true, at: t0)
        ledger.acknowledge(seen)
        ledger.occur(asking, trigger: .permission, unread: false, at: t0)
        XCTAssertEqual(CompanionEventMapper.unseenDone(ledger), [done.uuidString])
    }
}

final class CompanionUsageThrottleTests: XCTestCase {
    func testSendSkipAndWait() {
        var throttle = CompanionUsageThrottle(interval: 20)
        let a = Data("a".utf8), b = Data("b".utf8), c = Data("c".utf8)
        XCTAssertEqual(throttle.decide(a, now: t0), .send, "the first report goes at once")
        throttle.sent(a, at: t0)
        XCTAssertEqual(throttle.decide(a, now: t0.addingTimeInterval(1)), .skip, "the same figures are not sent twice")
        XCTAssertEqual(throttle.decide(a, now: t0.addingTimeInterval(500)), .skip)
        XCTAssertEqual(throttle.decide(b, now: t0.addingTimeInterval(5)), .wait(15), "a change too soon waits for the rest")
        XCTAssertEqual(throttle.decide(b, now: t0.addingTimeInterval(20)), .send)
        throttle.sent(b, at: t0.addingTimeInterval(20))
        XCTAssertEqual(throttle.decide(c, now: t0.addingTimeInterval(10)), .send,
                       "a clock that went backwards does not hold a report forever")
        throttle.reset()
        XCTAssertEqual(throttle.decide(b, now: t0.addingTimeInterval(21)), .send, "after a reset the same report goes again")
    }
}

@MainActor
private final class RecordingStream: CompanionStreamClient {
    var written = ""
    func write(_ data: Data) { written += String(decoding: data, as: UTF8.self) }
    func close() {}
}

@MainActor
final class CompanionUsageBridgeTests: XCTestCase {
    private var now = t0

    private func makeBridge() -> CompanionBridge {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.macName = "Test Mac"
        bridge.clock = { [unowned self] in now }
        return bridge
    }

    private func request(_ method: String, _ path: String, token: String? = nil) -> CompanionHTTPRequest {
        var headers: [String: String] = [:]
        if let token { headers["authorization"] = "Bearer \(token)" }
        return CompanionHTTPRequest(method: method, path: path, headers: headers, body: Data())
    }

    private func response(_ route: CompanionBridge.Route) -> CompanionHTTPResponse? {
        if case .respond(let response) = route { return response }
        return nil
    }

    private func token(_ bridge: CompanionBridge) throws -> String {
        let (_, token) = try XCTUnwrap(bridge.devices.register(name: "Wrist", kind: .watch, now: t0))
        return token
    }

    private func report(session: Double, redact: Bool) -> CompanionUsageReport {
        CompanionUsageMapper.report(
            entries: [UsageKey(provider: .claude, accountID: nil): UsageEntry(snapshot: claudeSnapshot(session: session))],
            accountName: { _ in "Personal" },
            redact: redact,
            now: now
        )
    }

    func testRouteNeedsATokenAndTheUsageStore() throws {
        let bridge = makeBridge()
        let token = try token(bridge)
        XCTAssertEqual(response(bridge.route(request("GET", "/v1/usage"), remote: "a"))?.status, 401)
        XCTAssertEqual(response(bridge.route(request("GET", "/v1/usage", token: "guess"), remote: "a"))?.status, 401)
        XCTAssertEqual(response(bridge.route(request("GET", "/v1/usage", token: token), remote: "a"))?.status, 404,
                       "a bridge without the usage store has no usage")
        XCTAssertFalse(bridge.capabilities.contains(CompanionWire.capabilityUsage))

        var redact = false
        bridge.redactDetails = { redact }
        bridge.usageReport = { [unowned self] in report(session: 25, redact: $0) }
        XCTAssertTrue(bridge.capabilities.contains(CompanionWire.capabilityUsage))
        XCTAssertEqual(response(bridge.route(request("POST", "/v1/usage", token: token), remote: "a"))?.status, 405)
        let ok = try XCTUnwrap(response(bridge.route(request("GET", "/v1/usage", token: token), remote: "a")))
        XCTAssertEqual(ok.status, 200)
        let decoded = try CompanionWire.makeDecoder().decode(CompanionUsageReport.self, from: ok.body)
        XCTAssertEqual(decoded.accounts.first?.window(.session)?.usedPercent, 25)
        XCTAssertEqual(decoded.accounts.first?.accountName, "Personal")

        redact = true
        let hidden = try XCTUnwrap(response(bridge.route(request("GET", "/v1/usage", token: token), remote: "a")))
        let redacted = try CompanionWire.makeDecoder().decode(CompanionUsageReport.self, from: hidden.body)
        XCTAssertNil(redacted.accounts.first?.accountName, "the route follows Redact details")

        let status = try XCTUnwrap(response(bridge.route(request("GET", "/v1/status", token: token), remote: "a")))
        let decodedStatus = try CompanionWire.makeDecoder().decode(CompanionStatus.self, from: status.body)
        XCTAssertTrue(decodedStatus.capabilities.contains("usage"))
        XCTAssertEqual(decodedStatus.doneSessionIDs, [])
    }

    func testUsageEventsAreThrottledAndSkipThePushExtension() throws {
        let bridge = makeBridge()
        var session = 10.0
        bridge.usageReport = { [unowned self] in report(session: session, redact: $0) }
        let watch = RecordingStream(), push = RecordingStream()
        let device = UUID()
        bridge.attach(watch, deviceID: device, lastEventID: nil, kind: CompanionWire.clientWatch)
        bridge.attach(push, deviceID: UUID(), lastEventID: nil, kind: CompanionWire.clientPushProvider)
        let opening = watch.written

        bridge.usageChanged()
        let first = String(watch.written.dropFirst(opening.count))
        XCTAssertTrue(first.hasPrefix("event: usage\ndata: {"), "a usage frame carries no id")
        XCTAssertFalse(first.contains("id: "))
        XCTAssertFalse(push.written.contains("usage"), "the Local Push extension is not woken for figures")

        bridge.usageChanged()
        XCTAssertEqual(watch.written.components(separatedBy: "event: usage").count - 1, 1, "unchanged figures are not resent")

        session = 20
        now = t0.addingTimeInterval(5)
        bridge.usageChanged()
        XCTAssertEqual(watch.written.components(separatedBy: "event: usage").count - 1, 1, "a change too soon waits")

        // A watch's stream waits a minute, not the iPhone's twenty seconds.
        now = t0.addingTimeInterval(CompanionBridge.usagePushInterval + 1)
        bridge.usageChanged()
        XCTAssertEqual(watch.written.components(separatedBy: "event: usage").count - 1, 1)
        now = t0.addingTimeInterval(CompanionBridge.watchUsagePushInterval + 1)
        bridge.usageChanged()
        XCTAssertEqual(watch.written.components(separatedBy: "event: usage").count - 1, 2)

        // Replay is for events: a client coming back gets none of the usage frames.
        XCTAssertTrue(bridge.replay(after: "\(bridge.epoch).0").isEmpty)
        bridge.stop()
    }
}

final class CompanionUsageWireTests: XCTestCase {
    func testReportRoundTripsThroughAnSSEFrame() throws {
        let report = CompanionUsageReport(generatedAt: t0, accounts: [
            CompanionUsageAccount(
                id: "claude.default", provider: "claude", providerName: "Claude", accountName: "Line one",
                plan: "Pro",
                windows: [CompanionUsageWindow(kind: .session, title: "Session limit", usedPercent: 42.5,
                                               resetsAt: t0.addingTimeInterval(90)),
                          CompanionUsageWindow(kind: .weekly, title: "Weekly limit", usedPercent: 100,
                                               resetNote: "Resets Nov 5")],
                limitReached: true, stale: true, updatedAt: t0, unavailable: nil, bestEffort: false
            ),
            CompanionUsageAccount(id: "codex.default", provider: "codex", providerName: "Codex", windows: [],
                                  updatedAt: t0, unavailable: .notSignedIn),
        ])
        let text = String(decoding: try CompanionWire.makeEncoder().encode(report), as: UTF8.self)
        let frame = CompanionSSE.frame(event: CompanionSSE.usageEventName, data: text)
        var parser = CompanionSSE.Parser()
        var message: CompanionSSE.Message?
        for line in frame.split(separator: "\n", omittingEmptySubsequences: false) {
            if let parsed = parser.feed(line: String(line)) { message = parsed }
        }
        let parsed = try XCTUnwrap(message)
        XCTAssertEqual(parsed.event, "usage")
        XCTAssertNil(parser.lastEventID, "usage never moves Last-Event-ID")
        let decoded = try CompanionWire.makeDecoder().decode(CompanionUsageReport.self, from: Data(parsed.data.utf8))
        XCTAssertEqual(decoded, report)
    }

    func testLenientDecodingOfANewerMac() throws {
        let json = """
        {"generatedAt":"2027-01-15T08:00:00.000Z","accounts":[
          {"id":"x","provider":"futurebot","updatedAt":"2027-01-15T08:00:00.000Z",
           "unavailable":"somethingNew","windows":[{"kind":"monthly","title":"Monthly","usedPercent":3}],
           "newField":true}
        ]}
        """
        let report = try CompanionWire.makeDecoder().decode(CompanionUsageReport.self, from: Data(json.utf8))
        let account = try XCTUnwrap(report.accounts.first)
        XCTAssertEqual(account.providerName, "futurebot")
        XCTAssertEqual(account.unavailable, .unreadable)
        XCTAssertEqual(account.windows.first?.kind, .other)
        XCTAssertFalse(account.stale)
        XCTAssertFalse(account.limitReached)
    }

    func testAnOlderStatusWithoutDoneStillDecodes() throws {
        let json = #"{"macName":"M","serverTime":"2027-01-15T08:00:00.000Z","attention":[],"capabilities":["events"]}"#
        let status = try CompanionWire.makeDecoder().decode(CompanionStatus.self, from: Data(json.utf8))
        XCTAssertNil(status.doneSessionIDs)
    }
}

@MainActor
private final class UsageMemoryStorage {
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
final class CompanionUsageLoopbackTests: XCTestCase {
    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// The watch's own client reads usage on connect, then takes the pushed
    /// change off the stream — and the events keep arriving beside it.
    func testWatchLinkReadsAndReceivesUsage() async throws {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.macName = "Loopback"
        var used = 12.0
        bridge.usageReport = { redact in
            CompanionUsageReport(generatedAt: Date(), accounts: [
                CompanionUsageAccount(id: "claude.default", provider: "claude", providerName: "Claude",
                                      windows: [CompanionUsageWindow(kind: .session, title: "Session limit", usedPercent: used)],
                                      updatedAt: t0),
            ])
        }
        bridge.start(ports: [0], loopbackOnly: true, advertise: false)
        defer { bridge.stop() }
        for _ in 0..<150 where bridge.port == nil {
            if case .failed(let reason) = bridge.runState { throw XCTSkip("listener could not start: \(reason)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let port = try XCTUnwrap(bridge.port)
        let (device, token) = try XCTUnwrap(bridge.devices.register(name: "Wrist", kind: .watch, now: Date()))

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let store = UsageMemoryStorage()
        store.token = token
        store.pairing = CompanionPairedMac(macID: bridge.macID, deviceID: device.id.uuidString, macName: "Loopback",
                                           lastHost: "127.0.0.1", lastPort: port, localHostName: nil)
        let link = CompanionLink(clientKind: CompanionWire.clientWatch, storage: store.storage,
                                 session: session, portRange: port...port)
        var reports: [CompanionUsageReport] = []
        var events: [CompanionEvent] = []
        link.onUsage = { reports.append($0) }
        link.onEvent = { events.append($0) }
        link.start()
        defer { link.stop() }

        try await waitUntil { link.isConnected && !reports.isEmpty }
        XCTAssertEqual(reports.last?.accounts.first?.window(.session)?.usedPercent, 12, "read with GET on connect")
        try await waitUntil { bridge.connectedDeviceIDs[device.id] != nil }

        used = 55
        bridge.usageChanged()
        try await waitUntil { reports.last?.accounts.first?.window(.session)?.usedPercent == 55 }
        XCTAssertTrue(events.isEmpty, "a usage frame is not an event")

        bridge.publish(CompanionEvent(id: "U1", ts: t0, kind: .turnDone, sessionID: "S"))
        try await waitUntil { events.contains { $0.id == "U1" } }
    }
}
