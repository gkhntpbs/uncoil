import XCTest
@testable import Uncoil

// A paired iPhone has to find its Mac again after the Mac's address, network
// or port changes, and after either app restarts — without pairing again. The
// decisions live in `Shared/CompanionReconnect.swift` (compiled into the phone
// too); the Mac's half is its stable identity and how it treats a phone's
// streams after a network change.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let macID = "6F1C1E0E-8E5B-4B8A-9C43-0D5B7E7A2F11"
private let otherMacID = "0B7E1D44-2C1A-4F7E-8B0C-5A9D3E6F7A88"

private func pairedMac(
    macID: String? = macID,
    host: String = "192.168.1.20",
    port: UInt16 = 7860,
    serviceName: String? = "Studio",
    localHostName: String? = "Studio.local"
) -> CompanionPairedMac {
    CompanionPairedMac(
        macID: macID, deviceID: "D", macName: "Studio", serviceName: serviceName,
        lastHost: host, lastPort: port, localHostName: localHostName
    )
}

final class CompanionReconnectPlannerTests: XCTestCase {
    /// The bug as it was: the first version kept only the IPv4 address it
    /// resolved at pairing, and every reconnect went to that address alone. A
    /// new DHCP lease or another network left the phone retrying a dead
    /// address until the user unpaired and paired again. The Mac, found by its
    /// id over Bonjour, must come first now — whatever its address.
    func testAMacWithANewAddressIsFoundByItsIDNotItsOldAddress() {
        let plan = CompanionReconnectPlanner.plan(
            for: pairedMac(),
            sightings: [
                CompanionServiceSighting(name: "Other Mac", macID: otherMacID),
                CompanionServiceSighting(name: "Studio", macID: macID),
            ],
            scanPorts: false
        )
        XCTAssertEqual(plan.first, .bonjour(serviceName: "Studio"))
        XCTAssertFalse(plan.contains(.bonjour(serviceName: "Other Mac")), "another Mac is never tried")
    }

    func testARenamedServiceIsStillThePairedMac() {
        // Bonjour renames on a name conflict ("Studio (2)"), and the user may
        // rename the Mac. The id decides.
        let plan = CompanionReconnectPlanner.plan(
            for: pairedMac(),
            sightings: [CompanionServiceSighting(name: "Studio (2)", macID: macID),
                        CompanionServiceSighting(name: "Studio", macID: otherMacID)],
            scanPorts: false
        )
        XCTAssertEqual(plan.first, .bonjour(serviceName: "Studio (2)"))
        XCTAssertFalse(plan.contains(.bonjour(serviceName: "Studio")))
    }

    func testFallbacksComeInOrderWithoutDuplicates() {
        let plan = CompanionReconnectPlanner.plan(for: pairedMac(), sightings: [], scanPorts: true)
        XCTAssertEqual(Array(plan.prefix(2)), [
            .direct(host: "192.168.1.20", port: 7860, source: .lastKnown),
            .direct(host: "Studio.local", port: 7860, source: .localHostName),
        ])
        let scanned = plan.dropFirst(2)
        XCTAssertTrue(scanned.allSatisfy { $0.source == .portScan })
        // Nine other ports on each of the two hosts — the last port is not
        // tried twice.
        XCTAssertEqual(scanned.count, 2 * (CompanionWire.portRange.count - 1))
        XCTAssertEqual(Set(plan).count, plan.count)
        XCTAssertTrue(plan.contains(.direct(host: "192.168.1.20", port: 7861, source: .portScan)),
                      "Uncoil restarted and found 7860 taken")
        XCTAssertTrue(plan.contains(.direct(host: "Studio.local", port: 7869, source: .portScan)))

        let quick = CompanionReconnectPlanner.plan(for: pairedMac(), sightings: [], scanPorts: false)
        XCTAssertFalse(quick.contains { $0.source == .portScan })
    }

    func testAPairingFromBeforeIDsMatchesByNameAndNeverScans() {
        let legacy = pairedMac(macID: nil, serviceName: nil, localHostName: nil)
        let plan = CompanionReconnectPlanner.plan(
            for: legacy,
            sightings: [CompanionServiceSighting(name: "Studio", macID: macID),
                        CompanionServiceSighting(name: "Other", macID: nil)],
            scanPorts: true
        )
        XCTAssertEqual(plan, [
            .bonjour(serviceName: "Studio"),
            .direct(host: "192.168.1.20", port: 7860, source: .lastKnown),
        ])
    }

    func testTheTokenGoesOnlyToThePairedMac() {
        let answered = CompanionProbe.answered(status: 401, macID: macID)
        XCTAssertEqual(CompanionReconnectPlanner.identify(answered, expectedMacID: macID, source: .portScan), .pairedMac)
        XCTAssertEqual(CompanionReconnectPlanner.identify(.answered(status: 401, macID: otherMacID),
                                                          expectedMacID: macID, source: .lastKnown), .otherMac,
                       "another Mac now holds the old address")
        XCTAssertEqual(CompanionReconnectPlanner.identify(.answered(status: 401, macID: nil),
                                                          expectedMacID: macID, source: .lastKnown), .otherMac)
        XCTAssertEqual(CompanionReconnectPlanner.identify(.unreachable, expectedMacID: macID, source: .bonjour), .unreachable)
        // Before ids, only the places the first version trusted.
        XCTAssertEqual(CompanionReconnectPlanner.identify(answered, expectedMacID: nil, source: .lastKnown), .pairedMac)
        XCTAssertEqual(CompanionReconnectPlanner.identify(answered, expectedMacID: nil, source: .bonjour), .pairedMac)
        XCTAssertEqual(CompanionReconnectPlanner.identify(answered, expectedMacID: nil, source: .portScan), .otherMac)
        XCTAssertEqual(CompanionReconnectPlanner.identify(answered, expectedMacID: nil, source: .localHostName), .otherMac)
    }

    func testOnlyA401EndsThePairing() {
        XCTAssertEqual(CompanionReconnectPlanner.outcome(status: 200), .connected)
        XCTAssertEqual(CompanionReconnectPlanner.outcome(status: 401), .revoked)
        for status in [0, 400, 403, 404, 429, 500, 503] {
            XCTAssertEqual(CompanionReconnectPlanner.outcome(status: status), .retry, "HTTP \(status)")
        }
    }

    func testBackoffGrowsAndCaps() {
        XCTAssertEqual((1...7).map { CompanionReconnectPlanner.backoff(failures: $0) }, [2, 4, 8, 16, 30, 30, 30])
        XCTAssertEqual(CompanionReconnectPlanner.backoff(failures: 0), 2)
    }

    func testAConnectionTeachesTheNewAddressAndTheID() {
        let status = CompanionStatus(
            macName: "Studio Pro", serverTime: t0, attention: [], capabilities: [],
            macID: macID, localHostName: "Studio-Pro.local"
        )
        let legacy = pairedMac(macID: nil, serviceName: nil, localHostName: nil)
        let next = CompanionReconnectPlanner.remember(legacy, host: "10.0.0.5", port: 7861, serviceName: "Studio Pro", status: status)
        XCTAssertEqual(next.macID, macID)
        XCTAssertEqual(next.lastHost, "10.0.0.5")
        XCTAssertEqual(next.lastPort, 7861)
        XCTAssertEqual(next.serviceName, "Studio Pro")
        XCTAssertEqual(next.localHostName, "Studio-Pro.local")
        XCTAssertEqual(next.macName, "Studio Pro")
        XCTAssertEqual(next.deviceID, "D")
        // A known id is never overwritten by what an answer claims.
        let pinned = CompanionReconnectPlanner.remember(pairedMac(), host: "h", port: 7860, serviceName: nil,
                                                       status: CompanionStatus(macName: "x", serverTime: t0, attention: [],
                                                                               capabilities: [], macID: otherMacID))
        XCTAssertEqual(pinned.macID, macID)
        XCTAssertEqual(pinned.serviceName, "Studio")
    }

    func testTheFirstVersionsSavedPairingStillLoads() throws {
        // What the first iPhone app wrote to its defaults.
        let saved = #"{"host":"192.168.1.20","port":7860,"macName":"Studio","deviceID":"D"}"#
        let mac = try JSONDecoder().decode(CompanionPairedMac.self, from: Data(saved.utf8))
        XCTAssertNil(mac.macID)
        XCTAssertEqual(mac.lastHost, "192.168.1.20")
        XCTAssertEqual(mac.lastPort, 7860)
        XCTAssertEqual(mac.macName, "Studio")
        let roundTrip = try JSONDecoder().decode(CompanionPairedMac.self, from: JSONEncoder().encode(pairedMac()))
        XCTAssertEqual(roundTrip, pairedMac())
    }

    func testOldAndNewWireShapesDecodeBothWays() throws {
        // A Mac from before ids sends neither field; a phone from before ids
        // ignores them.
        let old = #"{"token":"t","deviceID":"D","macName":"M"}"#
        let pair = try CompanionWire.makeDecoder().decode(CompanionPairResponse.self, from: Data(old.utf8))
        XCTAssertNil(pair.macID)
        let unknownState = #"{"appState":"pushProvider"}"#
        XCTAssertEqual(try CompanionWire.makeDecoder().decode(CompanionPresence.self, from: Data(unknownState.utf8)).appState,
                       .pushProvider)
    }
}

@MainActor
final class CompanionMacIdentityTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("companion-identity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testTheMacIDSurvivesARestartAndIsOwnerOnly() throws {
        let first = CompanionIdentityStore(directory: directory)
        XCTAssertNotNil(UUID(uuidString: first.macID))
        let second = CompanionIdentityStore(directory: directory)
        XCTAssertEqual(second.macID, first.macID)
        let path = directory.appendingPathComponent(CompanionIdentityStore.fileName).path
        let permissions = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        XCTAssertNotEqual(CompanionIdentityStore(directory: nil).macID, first.macID)
    }

    func testAnUnreadableIdentityIsReplacedByAValidOne() throws {
        let url = directory.appendingPathComponent(CompanionIdentityStore.fileName)
        try Data("{not json".utf8).write(to: url)
        let store = CompanionIdentityStore(directory: directory)
        XCTAssertNotNil(UUID(uuidString: store.macID))
        XCTAssertEqual(CompanionIdentityStore(directory: directory).macID, store.macID)
    }

    private func request(_ method: String, _ path: String, token: String? = nil, body: Any? = nil,
                         client: String? = nil) -> CompanionHTTPRequest {
        var headers: [String: String] = [:]
        if let token { headers["authorization"] = "Bearer \(token)" }
        if let client { headers["x-uncoil-client"] = client }
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        return CompanionHTTPRequest(method: method, path: path, headers: headers, body: data)
    }

    private func response(_ route: CompanionBridge.Route) throws -> CompanionHTTPResponse {
        guard case .respond(let response) = route else { throw XCTSkip("not a response") }
        return response
    }

    private func makeBridge() -> CompanionBridge {
        let bridge = CompanionBridge(
            devices: CompanionDeviceStore(directory: directory),
            identity: CompanionIdentityStore(directory: directory)
        )
        bridge.macName = "Studio"
        bridge.localHostName = "Studio.local"
        bridge.clock = { t0 }
        return bridge
    }

    private func pair(_ bridge: CompanionBridge) throws -> CompanionPairResponse {
        bridge.openPairing()
        let code = try XCTUnwrap(bridge.pairing.code)
        let answer = try response(bridge.route(request("POST", "/v1/pair", body: ["code": code, "deviceName": "Phone"]),
                                               remote: "10.0.0.9"))
        XCTAssertEqual(answer.status, 200)
        return try CompanionWire.makeDecoder().decode(CompanionPairResponse.self, from: answer.body)
    }

    func testEveryAnswerCarriesTheMacID() throws {
        let bridge = makeBridge()
        let paired = try pair(bridge)
        XCTAssertEqual(paired.macID, bridge.macID)
        XCTAssertEqual(paired.localHostName, "Studio.local")

        let unauthorized = try response(bridge.route(request("GET", "/v1/status"), remote: "a"))
        XCTAssertEqual(unauthorized.status, 401)
        XCTAssertTrue(unauthorized.headers.contains { $0.0 == CompanionWire.macIDHeader && $0.1 == bridge.macID },
                      "a phone checks who answered before it sends its token")

        let status = try response(bridge.route(request("GET", "/v1/status", token: paired.token), remote: "a"))
        let body = try CompanionWire.makeDecoder().decode(CompanionStatus.self, from: status.body)
        XCTAssertEqual(body.macID, bridge.macID)
        XCTAssertEqual(body.localHostName, "Studio.local")

        let head = String(decoding: CompanionHTTPResponse.eventStreamHead(macID: bridge.macID), as: UTF8.self)
        XCTAssertTrue(head.contains("\(CompanionWire.macIDHeader): \(bridge.macID)\r\n"))
    }

    /// Restarting Uncoil — on whatever port it gets — keeps the Mac's id and
    /// every pairing: the phone's token still works, and the phone recognises
    /// the Mac by the same id.
    func testARestartedMacKeepsItsIDAndItsPairings() throws {
        let before = makeBridge()
        let paired = try pair(before)
        let after = makeBridge()
        XCTAssertEqual(after.macID, before.macID)
        let status = try response(after.route(request("GET", "/v1/status", token: paired.token), remote: "a"))
        XCTAssertEqual(status.status, 200)
        XCTAssertTrue(status.headers.contains { $0.0 == CompanionWire.macIDHeader && $0.1 == paired.macID })
    }

    /// After a network change the Mac often still holds the phone's old
    /// streams half-open; it only notices when a write finally fails, which
    /// can take minutes. A phone reconnecting meanwhile must not be turned
    /// away with "too many streams".
    func testAPhoneReconnectingAfterANetworkChangeIsNotLockedOut() throws {
        let bridge = makeBridge()
        let paired = try pair(bridge)
        let deviceID = try XCTUnwrap(UUID(uuidString: paired.deviceID))
        let stale = [FakeCompanionStream(), FakeCompanionStream()]
        for stream in stale { bridge.attach(stream, deviceID: deviceID, lastEventID: nil) }

        let route = bridge.route(request("GET", "/v1/events", token: paired.token), remote: "b")
        guard case .stream(_, _, let kind) = route else { return XCTFail("refused: \(route)") }
        let fresh = FakeCompanionStream()
        bridge.attach(fresh, deviceID: deviceID, lastEventID: nil, kind: kind)
        XCTAssertTrue(stale.allSatisfy(\.closed))
        XCTAssertFalse(fresh.closed)
        XCTAssertEqual(bridge.connectedDeviceIDs[deviceID], 1)
    }

    func testTheLocalPushExtensionShowsAsBackgroundDelivery() throws {
        let bridge = makeBridge()
        let paired = try pair(bridge)
        let deviceID = try XCTUnwrap(UUID(uuidString: paired.deviceID))

        let app = FakeCompanionStream()
        bridge.attach(app, deviceID: deviceID, lastEventID: nil, kind: CompanionWire.clientApp)
        let presence: [String: Any] = ["watchPaired": true, "watchAppInstalled": true, "watchReachable": false, "appState": "active"]
        XCTAssertEqual(try response(bridge.route(request("POST", "/v1/presence", token: paired.token, body: presence),
                                                 remote: "a")).status, 204)

        let route = bridge.route(request("GET", "/v1/events", token: paired.token, client: "pushProvider"), remote: "a")
        guard case .stream(_, _, let kind) = route else { return XCTFail("refused: \(route)") }
        XCTAssertEqual(kind, CompanionWire.clientPushProvider)
        let provider = FakeCompanionStream()
        bridge.attach(provider, deviceID: deviceID, lastEventID: nil, kind: kind)
        XCTAssertFalse(app.closed, "the app and the extension each keep a stream")
        XCTAssertEqual(bridge.backgroundDeliveryDeviceIDs, [deviceID])

        // The extension's presence knows nothing of the watch and must not
        // wipe what the app reported.
        XCTAssertEqual(try response(bridge.route(request("POST", "/v1/presence", token: paired.token,
                                                         body: ["appState": "pushProvider"]), remote: "a")).status, 204)
        XCTAssertEqual(bridge.presence[deviceID]?.presence.watchPaired, true)

        let row = try XCTUnwrap(bridge.connectionSummary(enabled: true, now: t0)?.devices.first)
        XCTAssertTrue(row.backgroundDelivery)
        XCTAssertEqual(row.phoneLabel(now: t0), "iPhone connected, background delivery on")
        XCTAssertEqual(row.watch, .notReachable)

        bridge.detach(provider)
        XCTAssertTrue(bridge.backgroundDeliveryDeviceIDs.isEmpty)
        XCTAssertFalse(try XCTUnwrap(bridge.connectionSummary(enabled: true, now: t0)?.devices.first).backgroundDelivery)
    }
}

@MainActor
private final class FakeCompanionStream: CompanionStreamClient {
    var written = ""
    var closed = false
    func write(_ data: Data) { written += String(data: data, encoding: .utf8) ?? "" }
    func close() { closed = true }
}
