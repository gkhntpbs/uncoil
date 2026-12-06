import XCTest
@testable import Uncoil

// A paired watch finding its Mac again after the network changed: the
// addresses it keeps per network, the order it tries them in, when it scans
// the subnet for the Mac's id, and — over loopback — the very link the watch
// runs doing it against the real bridge.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func status(addresses: [String]? = nil, macID: String = "MAC") -> CompanionStatus {
    CompanionStatus(macName: "Studio", serverTime: t0, attention: [], capabilities: [], macID: macID,
                    localHostName: "Studio.local", addresses: addresses)
}

final class CompanionKnownHostsTests: XCTestCase {
    func testAPairingWithoutTheNewFieldsStillDecodesAndEncodesAsBefore() throws {
        let old = #"{"macID":"M","deviceID":"D","macName":"Studio","lastHost":"10.0.0.2","lastPort":7860}"#
        let mac = try JSONDecoder().decode(CompanionPairedMac.self, from: Data(old.utf8))
        XCTAssertEqual(mac.knownHosts, [])
        XCTAssertEqual(mac.networks, [])
        let encoded = String(decoding: try JSONEncoder().encode(mac), as: UTF8.self)
        XCTAssertFalse(encoded.contains("knownHosts"), "an empty list is not written: an older build reads it as before")
        let garbled = #"{"deviceID":"D","lastHost":"h","lastPort":1,"knownHosts":7,"networks":"x"}"#
        XCTAssertEqual(try JSONDecoder().decode(CompanionPairedMac.self, from: Data(garbled.utf8)).knownHosts, [])
    }

    func testRememberKeepsEveryAddressMostRecentFirstAndCapped() throws {
        var mac = CompanionPairedMac(macID: "MAC", deviceID: "D", macName: "Studio", lastHost: "10.0.0.2", lastPort: 7860)
        mac = CompanionReconnectPlanner.remember(mac, host: "192.168.1.20", port: 7860, serviceName: nil,
                                                 status: status(addresses: ["192.168.1.20", "192.168.1.21"]),
                                                 network: "192.168.1.0/24")
        XCTAssertEqual(mac.knownHosts, ["192.168.1.20", "192.168.1.21"])
        XCTAssertEqual(mac.networks, [CompanionNetworkHint(network: "192.168.1.0/24", host: "192.168.1.20")])

        mac = CompanionReconnectPlanner.remember(mac, host: "10.1.0.5", port: 7861, serviceName: nil,
                                                 status: status(addresses: ["10.1.0.5"]), network: "10.1.0.0/24")
        XCTAssertEqual(mac.knownHosts.first, "10.1.0.5")
        XCTAssertEqual(mac.networks.map(\.network), ["10.1.0.0/24", "192.168.1.0/24"], "most recent network first")
        XCTAssertEqual(mac.host(onNetwork: "192.168.1.0/24"), "192.168.1.20", "home is still remembered")

        for index in 0..<20 {
            mac = CompanionReconnectPlanner.remember(mac, host: "172.16.\(index).1", port: 7860, serviceName: nil,
                                                     status: status(), network: "172.16.\(index).0/24")
        }
        XCTAssertEqual(mac.knownHosts.count, CompanionPairedMac.maxKnownHosts)
        XCTAssertEqual(mac.networks.count, CompanionPairedMac.maxNetworks)
        XCTAssertEqual(mac.knownHosts.first, "172.16.19.1")
    }

    func testLocalNamesAndDuplicatesAreNotKnownHosts() {
        XCTAssertEqual(CompanionReconnectPlanner.mergedHosts(["A", "b"], adding: ["Studio.local", "B", " a ", ""]), ["B", "a"])
    }
}

final class CompanionReconnectOrderTests: XCTestCase {
    func testTheAddressForThisNetworkComesFirstThenTheRest() {
        let mac = CompanionPairedMac(macID: "MAC", deviceID: "D", macName: "Studio", lastHost: "10.1.0.5", lastPort: 7860,
                                     localHostName: "Studio.local", knownHosts: ["10.1.0.5", "192.168.1.21"],
                                     networks: [CompanionNetworkHint(network: "10.1.0.0/24", host: "10.1.0.5"),
                                                CompanionNetworkHint(network: "192.168.1.0/24", host: "192.168.1.20")])
        let home = CompanionReconnectPlanner.plan(for: mac, sightings: [], scanPorts: false, currentNetwork: "192.168.1.0/24")
        XCTAssertEqual(home, [
            .direct(host: "192.168.1.20", port: 7860, source: .lastKnown),
            .direct(host: "10.1.0.5", port: 7860, source: .lastKnown),
            .direct(host: "192.168.1.21", port: 7860, source: .knownHost),
            .direct(host: "Studio.local", port: 7860, source: .localHostName),
        ], "home first, no address twice")

        let unknown = CompanionReconnectPlanner.plan(for: mac, sightings: [], scanPorts: false, currentNetwork: "172.16.0.0/24")
        XCTAssertEqual(unknown.first, .direct(host: "10.1.0.5", port: 7860, source: .lastKnown))

        let scanned = CompanionReconnectPlanner.plan(for: mac, sightings: [], scanPorts: true, portRange: 7860...7861,
                                                     currentNetwork: "192.168.1.0/24")
        XCTAssertEqual(scanned.filter { $0.source == .portScan }.count, 3,
                       "the other port on the network's host, the last host and the .local name")
    }

    func testAPairingWithoutAnIDNeverTriesOtherAddresses() {
        let mac = CompanionPairedMac(macID: nil, deviceID: "D", macName: "Studio", lastHost: "10.0.0.2", lastPort: 7860,
                                     knownHosts: ["10.0.0.3"])
        XCTAssertFalse(CompanionReconnectPlanner.plan(for: mac, sightings: [], scanPorts: true).contains { $0.source == .knownHost })
        XCTAssertEqual(CompanionReconnectPlanner.identify(.answered(status: 401, macID: "X"), expectedMacID: nil, source: .subnetScan),
                       .otherMac)
    }

    func testAwayBackoffGrowsPastThirtySeconds() {
        XCTAssertEqual(CompanionReconnectPlanner.backoff(failures: 7, away: 0), 30)
        XCTAssertEqual(CompanionReconnectPlanner.backoff(failures: 7, away: 1), 60)
        XCTAssertEqual(CompanionReconnectPlanner.backoff(failures: 7, away: 2), 300)
        XCTAssertEqual(CompanionReconnectPlanner.backoff(failures: 7, away: 9), 900)
    }
}

final class CompanionRediscoveryPlannerTests: XCTestCase {
    private func decide(_ state: CompanionRediscoveryState = CompanionRediscoveryState(),
                        network: String? = "192.168.1.0/24", macID: Bool = true, tracks: Bool = true,
                        user: Bool = false, at now: Date = t0) -> CompanionRediscoveryDecision {
        CompanionRediscoveryPlanner.decide(hasMacID: macID, tracksNetwork: tracks, currentNetwork: network,
                                           state: state, userInitiated: user, now: now)
    }

    func testTheRules() {
        XCTAssertEqual(decide(), .scan, "never scanned this network: scan as soon as the direct steps fail")
        XCTAssertEqual(decide(macID: false), .directOnly, "never without the Mac's id")
        XCTAssertEqual(decide(tracks: false), .directOnly, "a device with Bonjour does not scan")
        XCTAssertEqual(decide(network: nil), .noWifi)

        var state = CompanionRediscoveryState()
        state.scanned(network: "192.168.1.0/24", at: t0, found: false)
        XCTAssertEqual(decide(state, at: t0.addingTimeInterval(59)), .directOnly)
        XCTAssertEqual(decide(state, at: t0.addingTimeInterval(60)), .scan, "again after a minute")
        XCTAssertEqual(decide(state, user: true, at: t0.addingTimeInterval(30)), .scan, "the user may ask after 30 s")
        XCTAssertEqual(decide(state, user: true, at: t0.addingTimeInterval(29)), .directOnly)
        XCTAssertEqual(decide(state, network: "10.0.0.0/24", at: t0.addingTimeInterval(1)), .scan, "another network")

        state.scanned(network: "192.168.1.0/24", at: t0, found: false)
        XCTAssertEqual(decide(state, at: t0.addingTimeInterval(299)), .directOnly)
        XCTAssertEqual(decide(state, at: t0.addingTimeInterval(300)), .scan, "then after 5 minutes")
        state.scanned(network: "192.168.1.0/24", at: t0, found: false)
        XCTAssertEqual(decide(state, at: t0.addingTimeInterval(899)), .directOnly)
        state.scanned(network: "192.168.1.0/24", at: t0, found: false)
        state.scanned(network: "192.168.1.0/24", at: t0, found: false)
        XCTAssertEqual(decide(state, at: t0.addingTimeInterval(1799)), .directOnly)
        XCTAssertEqual(decide(state, at: t0.addingTimeInterval(1800)), .scan, "then every 30 minutes")
        XCTAssertEqual(state.missedScans, 5)

        state.connected()
        XCTAssertEqual(decide(state, at: t0.addingTimeInterval(1)), .scan, "the next loss starts over")
        XCTAssertEqual(state.missedScans, 0)
    }

    func testNetworkKeys() {
        let address = CompanionIPv4("192.168.1.37")!.value
        XCTAssertEqual(CompanionNetworkKey.key(address: address, netmask: CompanionIPv4("255.255.255.0")!.value), "192.168.1.0/24")
        XCTAssertEqual(CompanionNetworkKey.key(address: address, netmask: CompanionIPv4("255.255.0.0")!.value), "192.168.1.0/24",
                       "wider than /24 is narrowed, as the scan is")
        XCTAssertEqual(CompanionNetworkKey.key(address: address, netmask: CompanionIPv4("255.255.255.192")!.value), "192.168.1.0/26")
        let wifi = CompanionInterfaceAddress(name: "en0", address: CompanionIPv4("10.0.0.9")!, netmask: CompanionIPv4("255.255.255.0")!)
        let wired = CompanionInterfaceAddress(name: "en5", address: CompanionIPv4("10.0.7.9")!, netmask: CompanionIPv4("255.255.255.0")!)
        XCTAssertEqual(CompanionInterfaces.networkKey([wired, wifi]), "10.0.0.0/24")
        XCTAssertEqual(CompanionInterfaces.networkKey([wired]), "10.0.7.0/24")
        XCTAssertNil(CompanionInterfaces.networkKey([]))
    }
}

@MainActor
final class CompanionScannerEarlyExitTests: XCTestCase {
    func testAMatchingIDEndsTheScan() async {
        let plan = CompanionScanPlan(hosts: (1...200).map { "10.0.0.\($0)" }, otherPorts: [])
        let scanner = CompanionScanner(plan: plan, concurrency: 4) { host, _ in
            if host == "10.0.0.3" {
                return .bridge(CompanionHello(service: CompanionWire.helloService, macID: "MAC", macName: "Studio",
                                              v: 1, pairing: CompanionWire.pairingApproval))
            }
            try? await Task.sleep(nanoseconds: 1_000_000)
            return .silent
        }
        scanner.stopWhen = { $0.macID == "MAC" }
        let found = await scanner.run()
        XCTAssertEqual(found.map(\.macID), ["MAC"])
        XCTAssertLessThan(scanner.probesSent, 20, "the rest of the subnet is never asked")
    }
}

@MainActor
final class CompanionStatusAddressesTests: XCTestCase {
    func testStatusListsTheMacsAddresses() throws {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.clock = { t0 }
        bridge.interfaceAddresses = { ["192.168.1.20", "192.168.1.21"] }
        let (device, token) = try XCTUnwrap(bridge.devices.register(name: "Wrist", kind: .watch, now: t0))
        guard case .respond(let answer) = bridge.route(companionSignedRequest("GET", "/v1/status", deviceID: device.id,
                                                                              token: token, now: t0), remote: "a")
        else { return XCTFail() }
        let decoded = try CompanionWire.makeDecoder().decode(CompanionStatus.self, from: answer.body)
        XCTAssertEqual(decoded.addresses, ["192.168.1.20", "192.168.1.21"])
        // An older client's shape: the extra keys are simply ignored.
        struct OldStatus: Decodable { var macName: String; var attention: [CompanionAttentionItem] }
        XCTAssertEqual(try JSONDecoder().decode(OldStatus.self, from: answer.body).macName, bridge.macName)
    }
}

private final class MemoryPairing {
    var pairing: CompanionPairedMac?
    var token: String?

    @MainActor var storage: CompanionLinkStorage {
        CompanionLinkStorage(loadPairing: { [unowned self] in pairing },
                             savePairing: { [unowned self] in pairing = $0 },
                             readToken: { [unowned self] in token })
    }
}

@MainActor
final class CompanionRediscoveryLoopbackTests: XCTestCase {
    private func startBridge(name: String = "Loopback") async throws -> (CompanionBridge, UInt16) {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.macName = name
        bridge.start(ports: [0], loopbackOnly: true, advertise: false)
        for _ in 0..<150 {
            if let port = bridge.port { return (bridge, port) }
            if case .failed(let reason) = bridge.runState { throw XCTSkip("listener could not start: \(reason)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw XCTSkip("listener never became ready")
    }

    private func waitUntil(_ timeout: TimeInterval = 15, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func pairWatch(_ bridge: CompanionBridge, port: UInt16, session: URLSession) async throws -> CompanionPairResponse {
        bridge.openPairing()
        return try await CompanionBridgeClient.pair(host: "127.0.0.1", port: port, code: try XCTUnwrap(bridge.pairing.code),
                                                    deviceName: "Wrist", kind: .watch, session: session)
    }

    /// The last address is dead, another the Mac reported is alive: one
    /// round finds it.
    func testADeadLastHostAndALiveKnownHostConnectInOneRound() async throws {
        let (bridge, port) = try await startBridge()
        defer { bridge.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let paired = try await pairWatch(bridge, port: port, session: session)
        let store = MemoryPairing()
        store.token = paired.token
        store.pairing = CompanionPairedMac(macID: paired.macID, deviceID: paired.deviceID, macName: paired.macName,
                                           lastHost: "127.0.0.2", lastPort: port, knownHosts: ["127.0.0.1"])
        let link = CompanionLink(clientKind: CompanionWire.clientWatch, storage: store.storage, session: session,
                                 portRange: port...port)
        link.start()
        defer { link.stop() }
        try await waitUntil { link.isConnected }
        XCTAssertEqual(link.pauseCount, 0, "no backoff: the first round connected")
        XCTAssertEqual(store.pairing?.lastHost, "127.0.0.1")
    }

    /// Nothing remembered answers; the subnet scan finds the Mac by id and
    /// the pairing learns the address for this network.
    func testASubnetScanFindsTheMacAndThePairingLearnsIt() async throws {
        let (bridge, port) = try await startBridge()
        defer { bridge.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let paired = try await pairWatch(bridge, port: port, session: session)
        let store = MemoryPairing()
        store.token = paired.token
        store.pairing = CompanionPairedMac(macID: paired.macID, deviceID: paired.deviceID, macName: paired.macName,
                                           lastHost: "127.0.0.2", lastPort: port)
        let link = CompanionLink(clientKind: CompanionWire.clientWatch, storage: store.storage, session: session,
                                 portRange: port...port)
        var scans = 0
        link.currentNetwork = { "127.0.0.0/24" }
        link.rescan = { id in
            scans += 1
            return id == paired.macID ? ("127.0.0.1", port) : nil
        }
        link.start()
        defer { link.stop() }
        try await waitUntil { link.isConnected }
        XCTAssertEqual(scans, 1)
        XCTAssertEqual(store.pairing?.lastHost, "127.0.0.1")
        XCTAssertEqual(store.pairing?.host(onNetwork: "127.0.0.0/24"), "127.0.0.1")
    }

    /// A scan hit that turns out to be another Mac never gets a signed
    /// request.
    func testAScanHitWithAnotherMacIDIsNeverSentASignedRequest() async throws {
        let (bridge, port) = try await startBridge()
        defer { bridge.stop() }
        let (other, otherPort) = try await startBridge(name: "Other")
        defer { other.stop() }
        var otherBytes = Data()
        other.rawRequestTap = { otherBytes.append($0) }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let paired = try await pairWatch(bridge, port: port, session: session)
        let store = MemoryPairing()
        store.token = paired.token
        store.pairing = CompanionPairedMac(macID: paired.macID, deviceID: paired.deviceID, macName: paired.macName,
                                           lastHost: "127.0.0.2", lastPort: port)
        let link = CompanionLink(clientKind: CompanionWire.clientWatch, storage: store.storage, session: session,
                                 portRange: port...port)
        link.currentNetwork = { "127.0.0.0/24" }
        link.rescan = { _ in ("127.0.0.1", otherPort) }
        var states: [CompanionLink.State] = []
        link.onState = { states.append($0) }
        link.start()
        defer { link.stop() }
        try await waitUntil { link.pauseCount >= 1 }
        XCTAssertFalse(link.isConnected)
        XCTAssertFalse(otherBytes.isEmpty, "the other Mac was probed")
        let text = String(decoding: otherBytes, as: UTF8.self).lowercased()
        XCTAssertFalse(text.contains(CompanionSigning.signatureHeader.lowercased()), "but never sent a signature")
        guard case .waiting(_, let reason) = states.last else { return XCTFail("waiting after the round") }
        XCTAssertEqual(reason, "Mac not found on 127.0.0.0/24.")
    }
}
