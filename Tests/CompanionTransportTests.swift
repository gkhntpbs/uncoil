import XCTest
@testable import Uncoil

// Stream while on screen, poll otherwise: the planner, the cadence, the
// deaf-stream demotion, the usage projection, the Mac's `/v1/poll` and its
// status frames — and, over loopback, the watch's link switching between
// the two against the real bridge.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

final class CompanionTransportPlannerTests: XCTestCase {
    private func decide(_ state: CompanionTransportState, poll: Bool = true, seconds: Int = 120,
                        demotedUntil: Date? = nil) -> CompanionTransport {
        CompanionTransportPlanner.decide(state: state, macSupportsPoll: poll, pollSeconds: seconds,
                                         demotedUntil: demotedUntil, lowPower: false, now: t0)
    }

    func testStreamOnScreenPollOtherwise() {
        XCTAssertEqual(decide(.active), .stream)
        XCTAssertEqual(decide(.inactive), .poll(seconds: 120))
        XCTAssertEqual(decide(.background), .poll(seconds: 120))
        XCTAssertEqual(decide(.background, poll: false), .stream, "a Mac without polls keeps today's behaviour")
        XCTAssertEqual(decide(.inactive, seconds: 1), .poll(seconds: 10), "clamped")
        XCTAssertEqual(decide(.inactive, seconds: 9999), .poll(seconds: 600))
        XCTAssertEqual(decide(.active, demotedUntil: t0.addingTimeInterval(1)), .poll(seconds: 20),
                       "deaf streams: poll, briskly, even on screen")
        XCTAssertEqual(decide(.active, demotedUntil: t0), .stream, "until the demotion ends")
    }

    func testCadence() {
        func seconds(_ running: Int, last: TimeInterval? = nil, permissions: Int = 0, lowPower: Bool = false) -> Int {
            CompanionPollCadence.seconds(
                activity: CompanionActivity(runningSessions: running, lastActiveAt: last.map { t0.addingTimeInterval(-$0) }),
                pendingPermissions: permissions, lowPower: lowPower, now: t0)
        }
        XCTAssertEqual(seconds(2), 20, "agents working: 20 s (D1)")
        XCTAssertEqual(seconds(0, permissions: 1), 20)
        XCTAssertEqual(seconds(0, last: 60), 120, "idle")
        XCTAssertEqual(seconds(0, last: 600), 300, "idle ten minutes")
        XCTAssertEqual(seconds(0), 300, "never busy")
        XCTAssertEqual(seconds(1, lowPower: true), 40)
        XCTAssertEqual(CompanionPollCadence.seconds(activity: nil, pendingPermissions: 0, lowPower: true, now: t0), 600)
    }

    func testTwoDeafStreamsInARowDemote() {
        var tracker = CompanionDeafStreamTracker()
        tracker.streamEnded(timedOut: true, heartbeats: 0, at: t0)
        XCTAssertFalse(tracker.isDemoted(at: t0))
        tracker.streamEnded(timedOut: true, heartbeats: 3, at: t0)
        tracker.streamEnded(timedOut: true, heartbeats: 0, at: t0)
        XCTAssertFalse(tracker.isDemoted(at: t0), "a stream that heard heartbeats breaks the run")
        tracker.streamEnded(timedOut: true, heartbeats: 0, at: t0)
        XCTAssertTrue(tracker.isDemoted(at: t0.addingTimeInterval(599)))
        XCTAssertFalse(tracker.isDemoted(at: t0.addingTimeInterval(600)))
        tracker.reset()
        XCTAssertNil(tracker.demotedUntil)
    }

    func testOnlyWhatIsShownCountsAsAChange() {
        let window = CompanionUsageWindow(kind: .session, title: "Session", usedPercent: 37.2, resetsAt: t0)
        let account = CompanionUsageAccount(id: "a", provider: "claude", providerName: "Claude", windows: [window], updatedAt: t0)
        var later = account
        later.updatedAt = t0.addingTimeInterval(300)
        later.windows[0].usedPercent = 37.4
        let a = CompanionUsageProjection(CompanionUsageReport(generatedAt: t0, accounts: [account]))
        let b = CompanionUsageProjection(CompanionUsageReport(generatedAt: t0.addingTimeInterval(9), accounts: [later]))
        XCTAssertEqual(a, b, "only updatedAt and a fraction of a percent changed")
        XCTAssertEqual(a.tag, b.tag)
        later.windows[0].usedPercent = 40
        XCTAssertNotEqual(CompanionUsageProjection(CompanionUsageReport(generatedAt: t0, accounts: [later])).tag, a.tag)

        let status = CompanionStatus(macName: "M", serverTime: t0, attention: [], capabilities: [],
                                     activity: CompanionActivity(runningSessions: 1, lastActiveAt: t0))
        var next = status
        next.serverTime = t0.addingTimeInterval(30)
        next.activity?.lastActiveAt = t0.addingTimeInterval(30)
        XCTAssertEqual(status.shownPart, next.shownPart)
        next.activity?.runningSessions = 0
        XCTAssertNotEqual(status.shownPart, next.shownPart)
    }
}

@MainActor
private final class RecordingStream: CompanionStreamClient {
    var written = ""
    func write(_ data: Data) { written += String(decoding: data, as: UTF8.self) }
    func close() {}
}

@MainActor
final class CompanionPollRouteTests: XCTestCase {
    private var now = t0
    private var running = 0

    private func makeBridge() -> CompanionBridge {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.clock = { [unowned self] in now }
        bridge.runningSessions = { [unowned self] in running }
        bridge.interfaceAddresses = { [] }
        bridge.usageReport = { _ in
            CompanionUsageReport(generatedAt: t0, accounts: [
                CompanionUsageAccount(id: "a", provider: "claude", providerName: "Claude",
                                      windows: [CompanionUsageWindow(kind: .session, title: "S", usedPercent: 10)], updatedAt: t0),
            ])
        }
        return bridge
    }

    private func poll(_ bridge: CompanionBridge, _ device: UUID, _ token: String,
                      headers: [String: String] = [:]) throws -> CompanionPollResponse {
        guard case .respond(let answer) = bridge.route(
            companionSignedRequest("GET", CompanionWire.pollPath, deviceID: device, token: token, headers: headers, now: now),
            remote: "a") else { throw XCTSkip("not a response") }
        XCTAssertEqual(answer.status, 200)
        return try CompanionWire.makeDecoder().decode(CompanionPollResponse.self, from: answer.body)
    }

    func testPollReturnsEventsAfterAnIDAndUsageOnlyWhenItChanged() throws {
        let bridge = makeBridge()
        let (device, token) = try XCTUnwrap(bridge.devices.register(name: "Wrist", kind: .watch, now: t0))
        XCTAssertTrue(bridge.capabilities.contains(CompanionWire.capabilityPoll))

        let first = try poll(bridge, device.id, token)
        XCTAssertEqual(first.events, [], "no id: start from now, never replay the ring")
        XCTAssertNil(first.lastEventID)
        XCTAssertNotNil(first.usage)
        let tag = try XCTUnwrap(first.usageTag)
        XCTAssertEqual(first.nextPollSeconds, 300, "nothing ever ran")

        bridge.publish(CompanionEvent(id: "E1", ts: t0, kind: .input, sessionID: "S"))
        let marker = try XCTUnwrap(try poll(bridge, device.id, token).lastEventID)
        bridge.publish(CompanionEvent(id: "E2", ts: t0, kind: .permission, sessionID: "S"))
        bridge.publish(CompanionEvent(id: "E3", ts: t0, kind: .turnDone, sessionID: "S"))
        running = 1
        let second = try poll(bridge, device.id, token, headers: ["Last-Event-ID": marker, CompanionWire.usageTagHeader: tag,
                                                                  CompanionWire.appStateHeader: "inactive"])
        XCTAssertEqual(second.events.map(\.event.id), ["E2", "E3"])
        XCTAssertNil(second.usage, "the tag still matches")
        XCTAssertEqual(second.usageTag, tag)
        XCTAssertEqual(second.nextPollSeconds, 20, "an agent is working")
        XCTAssertEqual(second.status.activity?.runningSessions, 1)
        XCTAssertEqual(bridge.presence[device.id]?.presence.appState, .inactive, "a poll is presence")
        XCTAssertTrue(bridge.connectionSummary(enabled: true)?.devices.first?.connected == true,
                      "a device polling on time counts as connected")
        now = t0.addingTimeInterval(2 * 20 + 31)
        XCTAssertFalse(bridge.connectionSummary(enabled: true)?.devices.first?.connected == true)
    }

    func testPollRefusesUnsigned() {
        let bridge = makeBridge()
        guard case .respond(let answer) = bridge.route(
            CompanionHTTPRequest(method: "GET", path: CompanionWire.pollPath, headers: [:], body: Data()), remote: "a")
        else { return XCTFail() }
        XCTAssertEqual(answer.status, 401)
    }

    func testAStreamStartsWithStatusAndUsageAndGetsAFrameOnChange() throws {
        let bridge = makeBridge()
        let (device, _) = try XCTUnwrap(bridge.devices.register(name: "Wrist", kind: .watch, now: t0))
        let stream = RecordingStream()
        bridge.attach(stream, deviceID: device.id, lastEventID: nil, kind: CompanionWire.clientWatch)
        let status = try XCTUnwrap(stream.written.range(of: "event: status"))
        let usage = try XCTUnwrap(stream.written.range(of: "event: usage"))
        XCTAssertLessThan(status.lowerBound, usage.lowerBound)
        stream.written = ""
        bridge.statusChanged()
        XCTAssertEqual(stream.written, "", "nothing changed (the clock aside): no frame")
        now = t0.addingTimeInterval(5)
        running = 2
        bridge.statusChanged()
        XCTAssertTrue(stream.written.contains("event: status"))
        XCTAssertTrue(stream.written.contains("\"runningSessions\":2"))

        let push = RecordingStream()
        bridge.attach(push, deviceID: device.id, lastEventID: nil, kind: CompanionWire.clientPushProvider)
        XCTAssertFalse(push.written.contains("event: status"), "the Local Push extension shows events, not state")
    }

    func testAWatchGetsUsageOnlyWhenWhatItShowsChangedAndAtMostEveryMinute() throws {
        var used = 10.0
        var stamp = t0
        let bridge = makeBridge()
        bridge.usageReport = { _ in
            CompanionUsageReport(generatedAt: stamp, accounts: [
                CompanionUsageAccount(id: "a", provider: "claude", providerName: "Claude",
                                      windows: [CompanionUsageWindow(kind: .session, title: "S", usedPercent: used)],
                                      updatedAt: stamp),
            ])
        }
        bridge.start(ports: [0], loopbackOnly: true, advertise: false)
        defer { bridge.stop() }
        let (device, _) = try XCTUnwrap(bridge.devices.register(name: "Wrist", kind: .watch, now: t0))
        let watch = RecordingStream()
        let phone = RecordingStream()
        bridge.attach(watch, deviceID: device.id, lastEventID: nil, kind: CompanionWire.clientWatch)
        bridge.attach(phone, deviceID: device.id, lastEventID: nil, kind: CompanionWire.clientApp)
        watch.written = ""
        phone.written = ""
        bridge.usageChanged()
        XCTAssertTrue(watch.written.contains("event: usage"))
        watch.written = ""
        phone.written = ""
        now = t0.addingTimeInterval(30)
        stamp = now
        bridge.usageChanged()
        XCTAssertTrue(phone.written.contains("event: usage"), "the iPhone gets the fresh timestamp")
        XCTAssertEqual(watch.written, "", "the watch would show the same thing")
        now = t0.addingTimeInterval(45)
        used = 50
        bridge.usageChanged()
        XCTAssertEqual(watch.written, "", "changed, but less than a minute after the last")
        now = t0.addingTimeInterval(61)
        bridge.usageChanged()
        XCTAssertTrue(watch.written.contains("event: usage"))
    }
}

private final class PollMemory {
    var pairing: CompanionPairedMac?
    var token: String?

    @MainActor var storage: CompanionLinkStorage {
        CompanionLinkStorage(loadPairing: { [unowned self] in pairing },
                             savePairing: { [unowned self] in pairing = $0 },
                             readToken: { [unowned self] in token })
    }
}

@MainActor
final class CompanionTransportLoopbackTests: XCTestCase {
    private func waitUntil(_ timeout: TimeInterval = 15, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Wrist down: polls only, no stream. Wrist up: a stream. Down again:
    /// the stream closes and polls resume — without finding the Mac again.
    func testTheWatchPollsOffScreenAndStreamsOnScreen() async throws {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.macName = "Loopback"
        bridge.start(ports: [0], loopbackOnly: true, advertise: false)
        defer { bridge.stop() }
        var port: UInt16 = 0
        for _ in 0..<150 where bridge.port == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        port = try XCTUnwrap(bridge.port)
        var paths: [String] = []
        bridge.rawRequestTap = { data in
            let line = String(decoding: data.prefix(64), as: UTF8.self)
            if let path = line.split(separator: " ").dropFirst().first { paths.append(String(path)) }
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        bridge.openPairing()
        let paired = try await CompanionBridgeClient.pair(host: "127.0.0.1", port: port, code: try XCTUnwrap(bridge.pairing.code),
                                                          deviceName: "Wrist", kind: .watch, session: session)
        let deviceID = try XCTUnwrap(UUID(uuidString: paired.deviceID))
        let store = PollMemory()
        store.token = paired.token
        store.pairing = CompanionPairedMac(macID: paired.macID, deviceID: paired.deviceID, macName: paired.macName,
                                           lastHost: "127.0.0.1", lastPort: port)
        let link = CompanionLink(clientKind: CompanionWire.clientWatch, storage: store.storage, session: session,
                                 portRange: port...port)
        link.adaptiveTransport = true
        link.presenceRepeats = false
        var statuses = 0
        link.onStatus = { _ in statuses += 1 }
        link.setTransportState(.inactive)
        link.start()
        defer { link.stop() }

        try await waitUntil { link.pollCount >= 1 }
        XCTAssertTrue(link.isConnected)
        XCTAssertEqual(link.streamOpenCount, 0)
        XCTAssertFalse(paths.contains("/v1/events"), "no stream while the screen is off")
        XCTAssertEqual(bridge.presence[deviceID]?.presence.appState, .inactive)

        link.setTransportState(.active)
        try await waitUntil { link.streamOpenCount == 1 && bridge.connectedDeviceIDs[deviceID] != nil }
        let statusesBefore = statuses
        bridge.publish(CompanionEvent(id: "W1", ts: Date(), kind: .permission, sessionID: "S"))
        try await waitUntil { statuses > statusesBefore || link.lastEventID != nil }

        let polls = link.pollCount
        link.setTransportState(.background)
        try await waitUntil { link.pollCount > polls && bridge.connectedDeviceIDs[deviceID] == nil }
        XCTAssertEqual(link.streamOpenCount, 1)
        XCTAssertEqual(paths.filter { $0 == "/v1/status" }.count, 2,
                       "one unsigned probe and one read, at the first connect; never around the stream or the switch")
        XCTAssertEqual(link.pauseCount, link.pollCount, "every pause was a wait between polls, never a backoff")
    }
}
