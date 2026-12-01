import XCTest
@testable import Uncoil

// The watch connecting to the Mac itself: device kinds and their lenient
// decoding, pairing as a watch, the iPhone-issued watch token, the status
// mapping for a watch-direct device — and, over loopback, the very client
// loop the watch app runs (`CompanionLink`, shared source) against the real
// bridge: pair → stream → event → presence → revoke.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func request(_ method: String, _ path: String, token: String? = nil, body: Any? = nil,
                     headers: [String: String] = [:]) -> CompanionHTTPRequest {
    var all = headers
    if let token { all["authorization"] = "Bearer \(token)" }
    let data = body.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data()
    return CompanionHTTPRequest(method: method, path: path, headers: all, body: data)
}

private func response(_ route: CompanionBridge.Route) -> CompanionHTTPResponse? {
    if case .respond(let response) = route { return response }
    return nil
}

private func status(_ route: CompanionBridge.Route) -> Int? { response(route)?.status }

// MARK: - Kinds and wire shapes

final class CompanionDeviceKindTests: XCTestCase {
    func testKindDecodesLeniently() throws {
        let decode = { (json: String) in try JSONDecoder().decode([CompanionDeviceKind].self, from: Data(json.utf8)) }
        XCTAssertEqual(try decode(#"["iphone","watch","toaster"]"#), [.iphone, .watch, .iphone],
                       "an unknown kind is an iPhone, the kind every older peer is")
    }

    func testDeviceWithoutKindIsAnIPhone() throws {
        // What `companion-devices.json` held before watches paired on their own.
        let old = #"{"id":"7A0C4C5E-31E3-4B1B-9E2F-8C8E2B8F3C11","name":"Phone","tokenHash":"ab","createdAt":0}"#
        let device = try JSONDecoder().decode(CompanionDevice.self, from: Data(old.utf8))
        XCTAssertEqual(device.kind, .iphone)
        XCTAssertNil(device.parentID)

        let garbled = #"{"id":"7A0C4C5E-31E3-4B1B-9E2F-8C8E2B8F3C11","name":"W","tokenHash":"ab","createdAt":0,"kind":7,"parentID":"nope"}"#
        let lenient = try JSONDecoder().decode(CompanionDevice.self, from: Data(garbled.utf8))
        XCTAssertEqual(lenient.kind, .iphone, "a mistyped kind does not drop the device")
        XCTAssertNil(lenient.parentID)
    }

    func testDeviceKindAndParentRoundTrip() throws {
        let parent = UUID()
        let device = CompanionDevice(id: UUID(), name: "W", tokenHash: "x", createdAt: t0, lastSeenAt: nil,
                                     kind: .watch, parentID: parent)
        let back = try JSONDecoder().decode(CompanionDevice.self, from: JSONEncoder().encode(device))
        XCTAssertEqual(back, device)
    }

    @MainActor
    func testStoreKeepsKindsAcrossALoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CompanionDeviceStore(directory: dir)
        _ = try XCTUnwrap(store.register(name: "Phone", now: t0))
        _ = try XCTUnwrap(store.register(name: "", kind: .watch, now: t0))
        let reloaded = CompanionDeviceStore(directory: dir)
        XCTAssertEqual(reloaded.devices.map(\.kind), [.iphone, .watch])
        XCTAssertEqual(reloaded.devices.last?.name, "Apple Watch", "a watch without a name gets a watch's name")
    }

    func testPairRequestKindIsOptionalOnTheWire() throws {
        let old = try JSONDecoder().decode(CompanionPairRequest.self, from: Data(#"{"code":"123456","deviceName":"P"}"#.utf8))
        XCTAssertNil(old.deviceKind)
        let watch = try JSONDecoder().decode(CompanionPairRequest.self,
                                             from: Data(#"{"code":"1","deviceName":"W","deviceKind":"watch"}"#.utf8))
        XCTAssertEqual(watch.deviceKind, .watch)
        let encoded = String(decoding: try JSONEncoder().encode(CompanionPairRequest(code: "1", deviceName: "P")), as: UTF8.self)
        XCTAssertFalse(encoded.contains("deviceKind"), "an iPhone's request is what the first version sent")
    }

    func testWatchDirectAppStateDecodes() throws {
        let body = try CompanionWire.makeDecoder().decode(CompanionPresence.self, from: Data(#"{"appState":"watchDirect"}"#.utf8))
        XCTAssertEqual(body.appState, .watchDirect)
        XCTAssertNil(body.watchPaired)
    }

    func testHandoffRoundTrips() throws {
        let handoff = CompanionWatchHandoff(macID: "M", macName: "Studio", host: "192.168.1.20", port: 7861,
                                            localHostName: "Studio.local", token: "t", deviceID: "d")
        XCTAssertEqual(try JSONDecoder().decode(CompanionWatchHandoff.self, from: JSONEncoder().encode(handoff)), handoff)
    }

    func testPairingMessages() {
        XCTAssertEqual(CompanionBridgeClient.pairingMessage(status: 403, server: "wrong code"),
                       "Wrong code. Check the code shown on the Mac.")
        XCTAssertTrue(CompanionBridgeClient.pairingMessage(status: 409, server: "too many paired devices; revoke one on the Mac")
            .hasPrefix("Too many devices"))
        XCTAssertTrue(CompanionBridgeClient.pairingMessage(status: 409, server: "pairing is not open on the Mac")
            .hasPrefix("Pairing is not open"))
    }
}

// MARK: - Bridge routes

@MainActor
final class CompanionWatchRouteTests: XCTestCase {
    private func makeBridge() -> CompanionBridge {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.clock = { t0 }
        return bridge
    }

    private func pair(_ bridge: CompanionBridge, kind: String?, name: String = "Device") throws -> CompanionPairResponse {
        bridge.openPairing()
        var body: [String: Any] = ["code": bridge.pairing.code!, "deviceName": name]
        if let kind { body["deviceKind"] = kind }
        let answer = try XCTUnwrap(response(bridge.route(request("POST", "/v1/pair", body: body), remote: "a")))
        XCTAssertEqual(answer.status, 200)
        return try CompanionWire.makeDecoder().decode(CompanionPairResponse.self, from: answer.body)
    }

    func testPairingAsAWatchStoresAWatch() throws {
        let bridge = makeBridge()
        _ = try pair(bridge, kind: "watch", name: "Gök's Watch")
        _ = try pair(bridge, kind: nil, name: "Phone")
        XCTAssertEqual(bridge.devices.devices.map(\.kind), [.watch, .iphone])
    }

    func testStatusListsTheWatchTokenCapability() throws {
        let bridge = makeBridge()
        let phone = try pair(bridge, kind: nil)
        let answer = try XCTUnwrap(response(bridge.route(request("GET", "/v1/status", token: phone.token), remote: "a")))
        let status = try CompanionWire.makeDecoder().decode(CompanionStatus.self, from: answer.body)
        XCTAssertTrue(status.capabilities.contains(CompanionWire.capabilityWatchToken))
        XCTAssertTrue(status.capabilities.contains(CompanionWire.capabilityPresence))
    }

    func testWatchTokenNeedsAPairedIPhone() throws {
        let bridge = makeBridge()
        XCTAssertEqual(status(bridge.route(request("POST", CompanionWire.watchTokenPath), remote: "a")), 401)
        XCTAssertEqual(status(bridge.route(request("POST", CompanionWire.watchTokenPath, token: "nope"), remote: "a")), 401)
        XCTAssertEqual(status(bridge.route(request("GET", CompanionWire.watchTokenPath), remote: "a")), 405)

        let watch = try pair(bridge, kind: "watch")
        XCTAssertEqual(status(bridge.route(request("POST", CompanionWire.watchTokenPath, token: watch.token), remote: "a")), 403,
                       "a watch cannot mint more devices")
        XCTAssertEqual(bridge.devices.devices.count, 1)
    }

    func testWatchTokenIssuesAWatchOfItsOwnAndReplacesTheLastOne() throws {
        let bridge = makeBridge()
        let phone = try pair(bridge, kind: nil, name: "Gök's iPhone")
        let phoneID = try XCTUnwrap(UUID(uuidString: phone.deviceID))

        let first = try XCTUnwrap(response(bridge.route(request("POST", CompanionWire.watchTokenPath, token: phone.token), remote: "a")))
        XCTAssertEqual(first.status, 200)
        let watch = try CompanionWire.makeDecoder().decode(CompanionPairResponse.self, from: first.body)
        XCTAssertNotEqual(watch.token, phone.token)
        XCTAssertEqual(watch.macID, bridge.macID)
        let stored = try XCTUnwrap(bridge.devices.devices.first { $0.id.uuidString == watch.deviceID })
        XCTAssertEqual(stored.kind, .watch)
        XCTAssertEqual(stored.parentID, phoneID)
        XCTAssertEqual(stored.name, "Apple Watch (Gök's iPhone)")
        XCTAssertEqual(status(bridge.route(request("GET", "/v1/status", token: watch.token), remote: "a")), 200)

        // The watch's stream is open when the iPhone asks again.
        let stream = FakeStream()
        bridge.attach(stream, deviceID: stored.id, lastEventID: nil, kind: CompanionWire.clientWatch)

        let second = try XCTUnwrap(response(bridge.route(
            request("POST", CompanionWire.watchTokenPath, token: phone.token, body: ["deviceName": "Wrist"]), remote: "a"
        )))
        let replacement = try CompanionWire.makeDecoder().decode(CompanionPairResponse.self, from: second.body)
        XCTAssertEqual(bridge.devices.devices.filter { $0.kind == .watch }.count, 1, "one watch per iPhone")
        XCTAssertEqual(bridge.devices.devices.last?.name, "Wrist")
        XCTAssertEqual(status(bridge.route(request("GET", "/v1/status", token: watch.token), remote: "a")), 401,
                       "the replaced watch token stops working")
        XCTAssertEqual(status(bridge.route(request("GET", "/v1/status", token: replacement.token), remote: "a")), 200)
        XCTAssertTrue(stream.closed, "the replaced watch's stream is dropped")
        XCTAssertNil(bridge.connectedDeviceIDs[stored.id])
        XCTAssertEqual(status(bridge.route(request("GET", "/v1/status", token: phone.token), remote: "a")), 200,
                       "the iPhone keeps its own pairing")
    }

    func testWatchTokenIsRateLimitedPerIPhone() throws {
        let bridge = makeBridge()
        let phone = try pair(bridge, kind: nil)
        for _ in 0..<CompanionBridge.watchTokenLimit {
            XCTAssertEqual(status(bridge.route(request("POST", CompanionWire.watchTokenPath, token: phone.token), remote: "a")), 200)
        }
        XCTAssertEqual(status(bridge.route(request("POST", CompanionWire.watchTokenPath, token: phone.token), remote: "a")), 429)
    }

    func testWatchClientGetsItsOwnStreamAndPresence() throws {
        let bridge = makeBridge()
        let watch = try pair(bridge, kind: "watch")
        let id = try XCTUnwrap(UUID(uuidString: watch.deviceID))
        XCTAssertEqual(CompanionBridge.clientKind("watch"), CompanionWire.clientWatch)
        XCTAssertEqual(CompanionBridge.clientKind("something-new"), CompanionWire.clientApp)
        let route = bridge.route(request("GET", "/v1/events", token: watch.token,
                                         headers: [CompanionWire.clientHeader.lowercased(): "watch"]), remote: "a")
        XCTAssertEqual(route, .stream(deviceID: id, lastEventID: nil, client: CompanionWire.clientWatch))

        let presence = request("POST", "/v1/presence", token: watch.token, body: ["appState": "watchDirect"])
        XCTAssertEqual(status(bridge.route(presence, remote: "a")), 204)
        XCTAssertEqual(bridge.presence[id]?.presence.appState, .watchDirect)
    }
}

@MainActor
private final class FakeStream: CompanionStreamClient {
    var written = Data()
    var closed = false
    func write(_ data: Data) { written.append(data) }
    func close() { closed = true }
}

// MARK: - Status mapping

final class CompanionWatchStatusTests: XCTestCase {
    private func device(_ name: String, kind: CompanionDeviceKind, seen: Date? = nil) -> CompanionDevice {
        CompanionDevice(id: UUID(), name: name, tokenHash: "x", createdAt: t0.addingTimeInterval(-86_400),
                        lastSeenAt: seen, kind: kind)
    }

    private func record(_ presence: CompanionPresence) -> CompanionPresenceRecord {
        CompanionPresenceRecord(presence: presence, receivedAt: t0)
    }

    private let watchDirect = CompanionPresence(watchPaired: nil, watchAppInstalled: nil, watchReachable: nil, appState: .watchDirect)
    private let missingApp = CompanionPresence(watchPaired: true, watchAppInstalled: false, watchReachable: false, appState: .active)

    private func summary(_ devices: [CompanionDevice], connected: [UUID], presence: [UUID: CompanionPresenceRecord] = [:])
        -> CompanionConnectionSummary {
        CompanionConnectionSummary.make(enabled: true, runState: .running(port: 7860), devices: devices,
                                        connected: Set(connected), presence: presence, now: t0)!
    }

    func testAWatchConnectedDirectlyIsGreen() {
        let watch = device("Wrist", kind: .watch)
        let phone = device("Phone", kind: .iphone)
        let result = summary([watch, phone], connected: [watch.id], presence: [watch.id: record(watchDirect)])
        XCTAssertEqual(result.health, .good)
        XCTAssertEqual(result.reason, .connected)
        XCTAssertEqual(result.headline, "Watch connected directly")
        XCTAssertEqual(result.devices[0].kind, .watch)
        XCTAssertEqual(result.devices[0].phoneLabel(now: t0), "Watch connected directly")
        XCTAssertEqual(result.devices[0].summaryLine(now: t0), "Watch connected directly")
        XCTAssertEqual(result.devices[1].summaryLine(now: t0), "iPhone never connected, Watch status unknown")
        XCTAssertEqual(CompanionPopoverHeadline(result).title, "Connected")
        XCTAssertTrue(CompanionPopoverHeadline(result).explanation.hasPrefix("The watch is connected to this Mac directly"))
        XCTAssertTrue(result.detail(now: t0).contains("Wrist: Watch connected directly"))
    }

    func testADirectWatchOutweighsAnIPhoneWithoutTheWatchApp() {
        let watch = device("Wrist", kind: .watch)
        let phone = device("Phone", kind: .iphone)
        let both = summary([watch, phone], connected: [watch.id, phone.id],
                           presence: [watch.id: record(watchDirect), phone.id: record(missingApp)])
        XCTAssertEqual(both.health, .good)
        XCTAssertEqual(both.headline, "Watch connected directly, iPhone connected")

        let phoneOnly = summary([watch, phone], connected: [phone.id], presence: [phone.id: record(missingApp)])
        XCTAssertEqual(phoneOnly.health, .degraded)
        XCTAssertEqual(phoneOnly.reason, .watchAppMissing)
    }

    func testAnOfflineWatchIsYellowNeverRed() {
        let watch = device("Wrist", kind: .watch, seen: t0.addingTimeInterval(-600))
        let result = summary([watch], connected: [])
        XCTAssertEqual(result.health, .degraded)
        XCTAssertEqual(result.reason, .noDeviceConnected)
        XCTAssertTrue(result.devices[0].phoneLabel(now: t0).hasPrefix("Watch last seen"))
        XCTAssertEqual(summary([device("New", kind: .watch)], connected: []).devices[0].phoneLabel(now: t0),
                       "Watch never connected")
    }

    func testAWatchWithItsScreenOffSaysSo() {
        let watch = device("Wrist", kind: .watch)
        var inactive = watchDirect
        inactive.appState = .inactive
        let result = summary([watch], connected: [watch.id], presence: [watch.id: record(inactive)])
        XCTAssertEqual(result.health, .good)
        XCTAssertEqual(result.devices[0].phoneLabel(now: t0), "Watch connected directly (screen off)")
    }

    func testSeveralWatches() {
        let a = device("A", kind: .watch), b = device("B", kind: .watch)
        XCTAssertEqual(summary([a, b], connected: [a.id, b.id]).headline, "2 watches connected directly")
    }

    @MainActor
    func testMenuRowForAWatchHasOneHalf() {
        let watch = device("Wrist", kind: .watch)
        let model = CompanionMenuModel(summary: summary([watch], connected: [watch.id]), now: t0)
        XCTAssertEqual(model.rows.map(\.text), ["Wrist — Watch connected directly"])
    }
}

// MARK: - The watch's client loop against the real bridge

/// The pairing and token the link reads, in memory — on the watch they live in
/// its own defaults and Keychain.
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
final class CompanionWatchLoopbackTests: XCTestCase {
    private func startBridge() async throws -> (CompanionBridge, UInt16) {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.macName = "Loopback"
        bridge.start(ports: [0], loopbackOnly: true, advertise: false)
        for _ in 0..<150 {
            if let port = bridge.port { return (bridge, port) }
            if case .failed(let reason) = bridge.runState { throw XCTSkip("listener could not start: \(reason)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw XCTSkip("listener never became ready")
    }

    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Pair with a code as a watch, connect with the watch's client loop,
    /// receive an event, report presence, then get revoked — the only thing
    /// that sends the watch back to pairing.
    func testWatchPairsStreamsReceivesAndIsRevoked() async throws {
        let (bridge, port) = try await startBridge()
        defer { bridge.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        // Pairing on the watch: the code typed on its keypad.
        bridge.openPairing()
        let code = try XCTUnwrap(bridge.pairing.code)
        do {
            _ = try await CompanionBridgeClient.pair(host: "127.0.0.1", port: port, code: "000000" == code ? "111111" : "000000",
                                                     deviceName: "Wrist", kind: .watch, session: session)
            XCTFail("a wrong code must fail")
        } catch CompanionLinkError.http(let status, let message) {
            XCTAssertEqual(status, 403)
            XCTAssertEqual(message, "Wrong code. Check the code shown on the Mac.")
        }
        let paired = try await CompanionBridgeClient.pair(host: "127.0.0.1", port: port, code: code,
                                                          deviceName: "Wrist", kind: .watch, session: session)
        XCTAssertEqual(paired.macID, bridge.macID)
        let deviceID = try XCTUnwrap(UUID(uuidString: paired.deviceID))
        XCTAssertEqual(bridge.devices.devices.first?.kind, .watch)

        let store = MemoryStorage()
        store.token = paired.token
        store.pairing = CompanionPairedMac(macID: paired.macID, deviceID: paired.deviceID, macName: paired.macName,
                                           lastHost: "127.0.0.1", lastPort: port, localHostName: nil)

        // No Bonjour and no path monitor: exactly what the watch has.
        let link = CompanionLink(clientKind: CompanionWire.clientWatch, storage: store.storage,
                                 session: session, portRange: port...port)
        var received: [CompanionEvent] = []
        var states: [CompanionLink.State] = []
        link.onEvent = { received.append($0) }
        link.onState = { states.append($0) }
        link.presence = {
            CompanionPresence(watchPaired: nil, watchAppInstalled: nil, watchReachable: nil, appState: .watchDirect)
        }
        link.start()
        defer { link.stop() }

        try await waitUntil { link.isConnected && bridge.connectedDeviceIDs[deviceID] != nil }
        XCTAssertEqual(store.pairing?.macName, "Loopback", "a connection updates the pairing")

        bridge.publish(CompanionEvent(id: "W1", ts: t0, kind: .permission, projectName: "p", sessionID: "S"))
        try await waitUntil { received.contains { $0.id == "W1" } }
        XCTAssertEqual(received.first?.kind, .permission)
        XCTAssertNotNil(link.lastEventID)

        // Presence goes out on connect; the Mac shows the watch as green.
        try await waitUntil { bridge.presence[deviceID]?.presence.appState == .watchDirect }
        let summary = try XCTUnwrap(bridge.connectionSummary(enabled: true))
        XCTAssertEqual(summary.health, .good)
        XCTAssertEqual(summary.headline, "Watch connected directly")

        // Revoked on the Mac: the stream drops, the next round gets a 401
        // from the right Mac, and the link stops for good.
        bridge.revoke(deviceID)
        try await waitUntil { if case .waiting = link.state { return true }; return link.state == .revoked }
        link.wake()
        try await waitUntil { link.state == .revoked }
        XCTAssertTrue(states.contains(.searching))
    }

    /// The other way to pair: the iPhone, already paired, asks for the
    /// watch's token and hands it over; the watch connects with it.
    func testIPhoneIssuedWatchTokenConnects() async throws {
        let (bridge, port) = try await startBridge()
        defer { bridge.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        bridge.openPairing()
        let phone = try await CompanionBridgeClient.pair(host: "127.0.0.1", port: port, code: try XCTUnwrap(bridge.pairing.code),
                                                         deviceName: "Phone", kind: .iphone, session: session)
        XCTAssertEqual(bridge.devices.devices.first?.kind, .iphone)
        let watch = try await CompanionBridgeClient.requestWatchToken(host: "127.0.0.1", port: port,
                credential: CompanionCredential(deviceID: phone.deviceID, token: phone.token),
                                                                      deviceName: nil, session: session)
        XCTAssertEqual(bridge.devices.devices.map(\.kind), [.iphone, .watch])

        let store = MemoryStorage()
        store.token = watch.token
        store.pairing = CompanionPairedMac(macID: watch.macID, deviceID: watch.deviceID, macName: watch.macName,
                                           lastHost: "127.0.0.1", lastPort: port)
        let link = CompanionLink(clientKind: CompanionWire.clientWatch, storage: store.storage,
                                 session: session, portRange: port...port)
        var received: [String] = []
        link.onEvent = { received.append($0.id) }
        link.start()
        defer { link.stop() }
        let watchID = try XCTUnwrap(UUID(uuidString: watch.deviceID))
        try await waitUntil { bridge.connectedDeviceIDs[watchID] != nil }
        bridge.publishTest()
        try await waitUntil { !received.isEmpty }

        do {
            _ = try await CompanionBridgeClient.requestWatchToken(host: "127.0.0.1", port: port,
                credential: CompanionCredential(deviceID: watch.deviceID, token: watch.token),
                                                                  deviceName: nil, session: session)
            XCTFail("a watch token cannot ask for another")
        } catch CompanionLinkError.http(let status, _) {
            XCTAssertEqual(status, 403)
        }
    }

    /// A watch whose pairing remembers a dead port finds the Mac on another
    /// port of the range, by its id.
    func testTheLinkFindsTheMacOnAnotherPort() async throws {
        let (bridge, port) = try await startBridge()
        defer { bridge.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        bridge.openPairing()
        let paired = try await CompanionBridgeClient.pair(host: "127.0.0.1", port: port, code: try XCTUnwrap(bridge.pairing.code),
                                                          deviceName: "Wrist", kind: .watch, session: session)
        let store = MemoryStorage()
        store.token = paired.token
        let stale: UInt16 = port == UInt16.max ? port - 1 : port + 1
        store.pairing = CompanionPairedMac(macID: paired.macID, deviceID: paired.deviceID, macName: paired.macName,
                                           lastHost: "127.0.0.1", lastPort: stale)
        let link = CompanionLink(clientKind: CompanionWire.clientWatch, storage: store.storage, session: session,
                                 portRange: min(port, stale)...max(port, stale))
        link.start()
        defer { link.stop() }
        try await waitUntil { link.isConnected }
        XCTAssertEqual(store.pairing?.lastPort, port, "the port that worked is remembered")
    }
}
