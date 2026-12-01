import AppKit
import SwiftUI
import XCTest
@testable import Uncoil

// Pairing a watch without typing anything: the subnet scan's planner and
// runner, the confirmation code and request ids, the Mac's request queue and
// routes, the notification's Allow / Deny path — and, over loopback, the whole
// flow with the real bridge and the watch's shared client: scan → hello →
// request → Allow → token → stream → event → "Watch connected directly".

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func request(_ method: String, _ path: String, token: String? = nil, body: Any? = nil) -> CompanionHTTPRequest {
    var headers: [String: String] = [:]
    if let token { headers["authorization"] = "Bearer \(token)" }
    let data = body.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data()
    return CompanionHTTPRequest(method: method, path: path, headers: headers, body: data)
}

private func response(_ route: CompanionBridge.Route) -> CompanionHTTPResponse? {
    if case .respond(let response) = route { return response }
    return nil
}

private func approval(_ route: CompanionBridge.Route) throws -> CompanionApprovalStatus {
    let body = try XCTUnwrap(response(route)).body
    return try CompanionWire.makeDecoder().decode(CompanionApprovalStatus.self, from: body)
}

// MARK: - Address math and the plan

final class CompanionScanPlanTests: XCTestCase {
    func testIPv4ParsesAndFormats() {
        XCTAssertEqual(CompanionIPv4("192.168.1.37")?.description, "192.168.1.37")
        XCTAssertEqual(CompanionIPv4("10.0.0.1")?.value, 0x0A00_0001)
        for bad in ["", "1.2.3", "1.2.3.4.5", "256.1.1.1", "1..2.3", "a.b.c.d", "1.2.3.-4", "١.2.3.4", "fe80::1"] {
            XCTAssertNil(CompanionIPv4(bad), bad)
        }
    }

    func testNetmaskPrefixLength() {
        XCTAssertEqual(CompanionIPv4("255.255.255.0")?.prefixLength, 24)
        XCTAssertEqual(CompanionIPv4("255.255.0.0")?.prefixLength, 16)
        XCTAssertEqual(CompanionIPv4("255.255.255.240")?.prefixLength, 28)
        XCTAssertEqual(CompanionIPv4("255.255.255.255")?.prefixLength, 32)
        XCTAssertEqual(CompanionIPv4("0.0.0.0")?.prefixLength, 0)
        XCTAssertNil(CompanionIPv4("255.0.255.0")?.prefixLength, "a mask with holes is not a prefix")
    }

    func testA24IsEveryHostOwnAddressFirstThenByDistance() {
        let hosts = CompanionScanPlan.hosts(around: CompanionIPv4("192.168.1.37")!, netmask: CompanionIPv4("255.255.255.0")!)
        XCTAssertEqual(hosts.count, 254)
        XCTAssertEqual(Array(hosts.prefix(5)), ["192.168.1.37", "192.168.1.36", "192.168.1.38", "192.168.1.35", "192.168.1.39"])
        XCTAssertFalse(hosts.contains("192.168.1.0"), "not the network address")
        XCTAssertFalse(hosts.contains("192.168.1.255"), "not the broadcast address")
        XCTAssertEqual(Set(hosts).count, 254)
        XCTAssertEqual(hosts.last, "192.168.1.254")
    }

    func testABiggerNetworkIsNarrowedToTheSurrounding24() {
        let hosts = CompanionScanPlan.hosts(around: CompanionIPv4("10.20.30.40")!, netmask: CompanionIPv4("255.255.0.0")!)
        XCTAssertEqual(hosts.count, 254, "never more than a /24")
        XCTAssertTrue(hosts.allSatisfy { $0.hasPrefix("10.20.30.") })
        let wide = CompanionScanPlan.hosts(around: CompanionIPv4("10.1.2.3")!, netmask: CompanionIPv4("255.0.0.0")!)
        XCTAssertEqual(wide.count, 254)
    }

    func testASmallerNetworkStaysSmall() {
        let hosts = CompanionScanPlan.hosts(around: CompanionIPv4("192.168.7.18")!, netmask: CompanionIPv4("255.255.255.240")!)
        XCTAssertEqual(hosts.count, 14)
        XCTAssertEqual(Set(hosts), Set((17...30).map { "192.168.7.\($0)" }))
        XCTAssertEqual(CompanionScanPlan.hosts(around: CompanionIPv4("10.0.0.1")!, netmask: CompanionIPv4("255.255.255.255")!), [])
        XCTAssertEqual(CompanionScanPlan.hosts(around: CompanionIPv4("10.0.0.1")!, netmask: CompanionIPv4("255.255.255.254")!), [])
    }

    func testInterfacesAndHintsMakeOnePlanWithoutDuplicates() {
        let wifi = CompanionInterfaceAddress(name: "en0", address: CompanionIPv4("192.168.1.37")!, netmask: CompanionIPv4("255.255.255.0")!)
        let plan = CompanionScanPlan.forInterfaces([wifi], hints: ["192.168.1.80", "not-an-address", "192.168.1.80"])
        XCTAssertEqual(plan.hosts.first, "192.168.1.80", "the last address that worked goes first")
        XCTAssertEqual(plan.hosts.count, 254)
        XCTAssertEqual(plan.firstPort, 7860)
        XCTAssertEqual(plan.otherPorts, Array(7861...7869))
        XCTAssertEqual(plan.firstPhase.count, 254)
        XCTAssertEqual(CompanionScanPlan.forInterfaces([]).hosts, [], "no address, nothing to scan")
    }

    func testTheSecondPhaseOnlyAsksHostsThatRefusedAndIsBounded() {
        let plan = CompanionScanPlan(hosts: (1...100).map { "10.0.0.\($0)" }, secondPhaseLimit: 3)
        let second = plan.secondPhase(answered: ["10.0.0.5", "10.0.0.9", "10.0.0.7", "10.0.0.50", "10.0.0.2"])
        XCTAssertEqual(Set(second.map(\.host)), ["10.0.0.2", "10.0.0.5", "10.0.0.7"], "plan order, capped at the limit")
        XCTAssertEqual(second.count, 3 * 9)
        XCTAssertFalse(second.contains { $0.port == 7860 })
        XCTAssertEqual(plan.secondPhase(answered: []).count, 0)
    }

    func testTheInterfaceReaderReturnsUsableAddresses() {
        // Whatever this Mac has; each entry must be a real Wi-Fi/Ethernet IPv4.
        for item in CompanionInterfaces.ipv4() {
            XCTAssertTrue(item.name.hasPrefix("en"))
            XCTAssertFalse(item.address.isLoopback)
            XCTAssertFalse(item.address.isLinkLocal)
            XCTAssertNotNil(item.netmask.prefixLength)
        }
    }
}

// MARK: - The runner

/// Counts probes in flight across the concurrent child tasks.
private actor FlightCounter {
    var now = 0
    var peak = 0
    func enter() { now += 1; peak = max(peak, now) }
    func leave() { now -= 1 }
}

@MainActor
final class CompanionScannerTests: XCTestCase {
    private func hello(_ id: String, approval: Bool = true) -> CompanionHello {
        CompanionHello(service: "uncoil", macID: id, macName: "Mac \(id)", v: 1, pairing: approval ? "approval" : nil)
    }

    func testConcurrencyIsBoundedAndEveryProbeIsSentOnce() async {
        let counter = FlightCounter()
        let plan = CompanionScanPlan(hosts: (1...254).map { "10.0.0.\($0)" })
        let scanner = CompanionScanner(plan: plan, concurrency: 24) { _, _ in
            await counter.enter()
            try? await Task.sleep(nanoseconds: 2_000_000)
            await counter.leave()
            return .silent
        }
        var progress: [CompanionScanProgress] = []
        scanner.onProgress = { progress.append($0) }
        let found = await scanner.run()
        XCTAssertEqual(found, [])
        XCTAssertEqual(scanner.probesSent, 254, "silent hosts get no second phase")
        XCTAssertLessThanOrEqual(scanner.peakInFlight, 24)
        let peak = await counter.peak
        XCTAssertLessThanOrEqual(peak, 24)
        XCTAssertGreaterThan(peak, 1, "the scan does run in parallel")
        XCTAssertEqual(progress.last?.done, progress.last?.total)
        XCTAssertEqual(progress.last?.fraction, 1)
    }

    /// A Mac whose 7860 is taken by an older Uncoil, with a newer one on
    /// 7861: both are listed.
    func testTwoUncoilsOnOneMac() async {
        let plan = CompanionScanPlan(hosts: ["10.0.0.1"])
        let scanner = CompanionScanner(plan: plan, concurrency: 4) { _, port in
            switch port {
            case 7860: return .legacyBridge(macID: "OLD")
            case 7861: return .bridge(CompanionHello(service: "uncoil", macID: "NEW", macName: "Dev", v: 1, pairing: "approval"))
            default: return .refused
            }
        }
        let found = await scanner.run()
        XCTAssertEqual(found.map(\.macID), ["OLD", "NEW"])
        XCTAssertEqual(found.last?.port, 7861)
    }

    func testMacsAreReportedAsTheyAppearOnceEach() async {
        let plan = CompanionScanPlan(hosts: ["10.0.0.1", "10.0.0.2", "10.0.0.3", "10.0.0.4"])
        let scanner = CompanionScanner(plan: plan, concurrency: 4) { host, port in
            switch (host, port) {
            case ("10.0.0.2", 7860): return .bridge(CompanionHello(service: "uncoil", macID: "A", macName: "Studio", v: 1, pairing: "approval"))
            // The same Mac on a second address (Wi-Fi and Ethernet) is one Mac.
            case ("10.0.0.3", 7860): return .bridge(CompanionHello(service: "uncoil", macID: "A", macName: "Studio", v: 1, pairing: "approval"))
            case ("10.0.0.4", 7860): return .legacyBridge(macID: "OLD")
            default: return .silent
            }
        }
        var announced: [String] = []
        scanner.onFound = { announced.append($0.macID) }
        let found = await scanner.run()
        XCTAssertEqual(Set(announced), ["A", "OLD"])
        XCTAssertEqual(announced.count, 2)
        XCTAssertEqual(found.first { $0.macID == "A" }?.supportsApproval, true)
        XCTAssertEqual(found.first { $0.macID == "OLD" }?.supportsApproval, false, "an older Uncoil pairs with a code")
    }

    func testRefusedHostsGetTheRestOfTheRange() async {
        let plan = CompanionScanPlan(hosts: ["10.0.0.1", "10.0.0.2", "10.0.0.3"])
        let asked = ProbeLog()
        let scanner = CompanionScanner(plan: plan, concurrency: 8) { host, port in
            await asked.add(host, port)
            switch (host, port) {
            case ("10.0.0.1", 7860): return .refused          // a machine, but not on 7860
            case ("10.0.0.1", 7863): return .bridge(CompanionHello(service: "uncoil", macID: "M", macName: "Mac", v: 1, pairing: "approval"))
            case ("10.0.0.2", 7860): return .silent           // nothing there
            case ("10.0.0.3", 7860): return .bridge(CompanionHello(service: "uncoil", macID: "N", macName: "Other", v: 1, pairing: "approval"))
            default: return .refused
            }
        }
        let found = await scanner.run()
        XCTAssertEqual(Set(found.map(\.macID)), ["M", "N"])
        XCTAssertEqual(found.first { $0.macID == "M" }?.port, 7863)
        let log = await asked.entries
        XCTAssertFalse(log.contains { $0.0 == "10.0.0.2" && $0.1 != 7860 }, "a silent host is not asked again")
        XCTAssertEqual(log.filter { $0.0 == "10.0.0.3" }.count, 10, "a Mac may run a second Uncoil on another port")
        XCTAssertEqual(log.filter { $0.0 == "10.0.0.1" }.count, 10, "7860, then 7861–7869")
    }

    func testCancellingStopsTheScan() async {
        let plan = CompanionScanPlan(hosts: (1...254).map { "10.0.0.\($0)" })
        let scanner = CompanionScanner(plan: plan, concurrency: 8) { host, _ in
            if host == "10.0.0.1" { return .bridge(CompanionHello(service: "uncoil", macID: "A", macName: "A", v: 1, pairing: "approval")) }
            try? await Task.sleep(nanoseconds: 20_000_000)
            return .silent
        }
        let task = Task { @MainActor in await scanner.run() }
        scanner.onFound = { _ in task.cancel() }
        let found = await task.value
        XCTAssertEqual(found.map(\.macID), ["A"])
        XCTAssertLessThan(scanner.probesSent, 40, "nothing new is sent once cancelled")
    }
}

private actor ProbeLog {
    var entries: [(String, UInt16)] = []
    func add(_ host: String, _ port: UInt16) { entries.append((host, port)) }
}

// MARK: - Codes and ids

final class CompanionApprovalCodeTests: XCTestCase {
    func testTheConfirmationCodeIsFourDigitsAndStable() {
        let code = CompanionApprovalCode.confirmationCode(requestID: "abcdefghijklmnopqrstuvwx", publicNonce: "nonce-123")
        XCTAssertEqual(code.count, 4)
        XCTAssertTrue(code.allSatisfy(\.isNumber))
        XCTAssertEqual(code, CompanionApprovalCode.confirmationCode(requestID: "abcdefghijklmnopqrstuvwx", publicNonce: "nonce-123"))
        XCTAssertEqual(CompanionApprovalCode.grouped("4829"), "48 29")
        // Spread: many requests do not collapse onto a few codes.
        let codes = Set((0..<400).map { _ in
            CompanionApprovalCode.confirmationCode(requestID: CompanionApprovalCode.newRequestID(), publicNonce: CompanionApprovalCode.newNonce())
        })
        XCTAssertGreaterThan(codes.count, 350)
    }

    func testRequestIDsAreUnguessable() {
        let ids = (0..<1000).map { _ in CompanionApprovalCode.newRequestID() }
        XCTAssertEqual(Set(ids).count, 1000)
        for id in ids.prefix(20) {
            XCTAssertEqual(id.count, 43, "32 random bytes, base64url")
            XCTAssertTrue(CompanionApprovalCode.isValidRequestID(id))
        }
        // At least 128 bits: 22 base64url characters carry 132.
        XCTAssertGreaterThanOrEqual(CompanionWire.requestIDMinLength * 6, 128)
        XCTAssertFalse(CompanionApprovalCode.isValidRequestID(String(repeating: "a", count: 21)), "too short to be 128 bits")
        XCTAssertFalse(CompanionApprovalCode.isValidRequestID(String(repeating: "a", count: 65)))
        XCTAssertFalse(CompanionApprovalCode.isValidRequestID("aaaaaaaaaaaaaaaaaaaaaa/b"), "base64url only")
        XCTAssertFalse(CompanionApprovalCode.isValidRequestID("aaaaaaaaaaaaaaaaaaaaaa b"))
        XCTAssertFalse(CompanionApprovalCode.isValidRequestID("../../../../../../v1/status"))
    }
}

// MARK: - The queue

final class CompanionPairRequestQueueTests: XCTestCase {
    private let id = String(repeating: "A", count: 43)

    private func submit(_ queue: inout CompanionPairRequestQueue, _ id: String, at time: Date = t0,
                        name: String = "Wrist") -> CompanionPendingPair? {
        if case .created(let request) = queue.submit(requestID: id, deviceName: name, kind: .watch, publicNonce: "nonce-1",
                                                     remote: "10.0.0.9", now: time) {
            return request
        }
        return nil
    }

    func testAllowedRequestIsCollectedOnce() throws {
        var queue = CompanionPairRequestQueue()
        let request = try XCTUnwrap(submit(&queue, id))
        XCTAssertEqual(request.confirmationCode, CompanionApprovalCode.confirmationCode(requestID: id, publicNonce: "nonce-1"))
        XCTAssertEqual(queue.pending(now: t0).map(\.handle), [request.handle])
        XCTAssertEqual(queue.poll(requestID: id, now: t0), .state(request))
        XCTAssertTrue(queue.approve(handle: request.handle, now: t0.addingTimeInterval(5)))
        XCTAssertFalse(queue.approve(handle: request.handle, now: t0.addingTimeInterval(6)), "only a pending request can be allowed")
        XCTAssertTrue(queue.pending(now: t0.addingTimeInterval(6)).isEmpty)
        guard case .collect(let collected) = queue.poll(requestID: id, now: t0.addingTimeInterval(7)) else {
            return XCTFail("the first poll after Allow collects")
        }
        XCTAssertEqual(collected.handle, request.handle)
        guard case .state(let after) = queue.poll(requestID: id, now: t0.addingTimeInterval(8)) else { return XCTFail() }
        XCTAssertEqual(after.state, .consumed, "the token goes out once")
    }

    func testDenyAndExpiry() throws {
        var queue = CompanionPairRequestQueue()
        let denied = try XCTUnwrap(submit(&queue, id))
        XCTAssertTrue(queue.deny(handle: denied.handle, now: t0))
        XCTAssertFalse(queue.approve(handle: denied.handle, now: t0), "a denied request cannot be allowed")
        guard case .state(let state) = queue.poll(requestID: id, now: t0.addingTimeInterval(1)) else { return XCTFail() }
        XCTAssertEqual(state.state, .denied)

        let other = String(repeating: "B", count: 43)
        let late = try XCTUnwrap(submit(&queue, other))
        let expiry = t0.addingTimeInterval(CompanionPairRequestQueue.lifetime)
        XCTAssertFalse(queue.approve(handle: late.handle, now: expiry), "too late to allow")
        guard case .state(let expired) = queue.poll(requestID: other, now: expiry) else { return XCTFail() }
        XCTAssertEqual(expired.state, .expired)
        // Remembered a while, then forgotten.
        XCTAssertEqual(queue.poll(requestID: other, now: expiry.addingTimeInterval(CompanionPairRequestQueue.linger + 1)), .unknown)
    }

    func testAnAllowedRequestNobodyCollectsExpiresWithoutAToken() throws {
        var queue = CompanionPairRequestQueue()
        let request = try XCTUnwrap(submit(&queue, id))
        let click = t0.addingTimeInterval(CompanionPairRequestQueue.lifetime - 1)
        XCTAssertTrue(queue.approve(handle: request.handle, now: click))
        let later = click.addingTimeInterval(CompanionPairRequestQueue.collectWindow)
        XCTAssertEqual(queue.prune(now: later), [request.handle])
        guard case .state(let state) = queue.poll(requestID: id, now: later) else { return XCTFail() }
        XCTAssertEqual(state.state, .expired)
    }

    func testLimitsAndRetries() throws {
        var queue = CompanionPairRequestQueue()
        for index in 0..<CompanionPairRequestQueue.maxPending {
            XCTAssertNotNil(submit(&queue, String(repeating: "\(index)", count: 30)))
        }
        XCTAssertEqual(queue.submit(requestID: String(repeating: "z", count: 30), deviceName: "W", kind: .watch,
                                    publicNonce: "nonce-1", remote: "x", now: t0), .full)
        // The same request again is a retry, not a new one.
        guard case .existing = queue.submit(requestID: String(repeating: "0", count: 30), deviceName: "Wrist", kind: .watch,
                                            publicNonce: "nonce-1", remote: "x", now: t0) else { return XCTFail() }
        // The same id with something else is refused.
        XCTAssertEqual(queue.submit(requestID: String(repeating: "0", count: 30), deviceName: "Wrist", kind: .watch,
                                    publicNonce: "other-nonce", remote: "x", now: t0), .conflict)
        // Expired requests free their places.
        XCTAssertNotNil(submit(&queue, String(repeating: "y", count: 30), at: t0.addingTimeInterval(CompanionPairRequestQueue.lifetime)))
    }
}

// MARK: - The routes

@MainActor
final class CompanionApprovalRouteTests: XCTestCase {
    private var now = t0

    private func makeBridge() -> CompanionBridge {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.clock = { [unowned self] in now }
        bridge.macName = "Studio"
        return bridge
    }

    private func ask(_ bridge: CompanionBridge, id: String = CompanionApprovalCode.newRequestID(), name: String = "Wrist",
                     nonce: String = "public-nonce", remote: String = "10.0.0.9") -> CompanionBridge.Route {
        bridge.route(request("POST", "/v1/pair/request", body: [
            "deviceName": name, "deviceKind": "watch", "requestID": id, "publicNonce": nonce,
        ]), remote: remote)
    }

    private func poll(_ bridge: CompanionBridge, _ id: String, remote: String = "10.0.0.9") -> CompanionBridge.Route {
        bridge.route(request("GET", "/v1/pair/request/\(id)"), remote: remote)
    }

    func testHelloNamesTheMacAndRevealsNoSecret() throws {
        let bridge = makeBridge()
        bridge.openPairing()
        let answer = try XCTUnwrap(response(bridge.route(request("GET", "/v1/hello"), remote: "10.0.0.9")))
        XCTAssertEqual(answer.status, 200, "no token needed")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: answer.body) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["service", "macID", "macName", "v", "pairing"], "nothing else, ever")
        let hello = try JSONDecoder().decode(CompanionHello.self, from: answer.body)
        XCTAssertEqual(hello, CompanionHello(service: "uncoil", macID: bridge.macID, macName: "Studio", v: 1, pairing: "approval"))
        let text = String(decoding: answer.body, as: UTF8.self)
        XCTAssertFalse(text.contains(try XCTUnwrap(bridge.pairing.code)), "never the pairing code")
        XCTAssertEqual(response(bridge.route(request("POST", "/v1/hello"), remote: "a"))?.status, 405)
    }

    func testStatusListsApprovalPairing() throws {
        XCTAssertTrue(CompanionBridge.capabilities.contains(CompanionWire.capabilityApprovalPairing))
    }

    func testAllowedRequestGetsItsTokenOnceAndTheTokenWorks() throws {
        let bridge = makeBridge()
        var raised: [CompanionPendingPair] = []
        var resolved: [UUID] = []
        bridge.onPairRequest = { raised.append($0) }
        bridge.onPairRequestResolved = { resolved.append($0) }
        let id = CompanionApprovalCode.newRequestID()

        let first = try approval(ask(bridge, id: id))
        XCTAssertEqual(response(ask(bridge, id: id))?.status, 200, "a retry of the same request is not a new one")
        XCTAssertEqual(first.state, .pending)
        XCTAssertEqual(first.confirmationCode, CompanionApprovalCode.confirmationCode(requestID: id, publicNonce: "public-nonce"))
        XCTAssertNil(first.pairing)
        XCTAssertEqual(raised.count, 1)
        XCTAssertEqual(raised.first?.confirmationCode, first.confirmationCode, "the Mac shows the code the watch shows")

        // Waiting: still no token, and the summary asks for attention.
        XCTAssertEqual(try approval(poll(bridge, id)).state, .pending)
        XCTAssertEqual(bridge.pendingPairRequests().count, 1)
        XCTAssertTrue(bridge.devices.devices.isEmpty, "nothing is paired before Allow")

        let handle = try XCTUnwrap(raised.first?.handle)
        XCTAssertTrue(bridge.approvePairRequest(handle))
        XCTAssertEqual(resolved, [handle], "the notification goes away")
        XCTAssertTrue(bridge.devices.devices.isEmpty, "the device is added when it collects its token")

        let collected = try approval(poll(bridge, id))
        XCTAssertEqual(collected.state, .approved)
        let pairing = try XCTUnwrap(collected.pairing)
        XCTAssertEqual(pairing.macID, bridge.macID)
        XCTAssertEqual(bridge.devices.devices.map(\.kind), [.watch])
        XCTAssertEqual(bridge.devices.devices.first?.name, "Wrist")
        XCTAssertEqual(response(bridge.route(request("GET", "/v1/status", token: pairing.token), remote: "a"))?.status, 200)

        let again = try approval(poll(bridge, id))
        XCTAssertEqual(again.state, .consumed)
        XCTAssertNil(again.pairing, "the token is issued only once")
        XCTAssertEqual(bridge.devices.devices.count, 1)
    }

    func testDeniedAndExpiredRequestsIssueNothing() throws {
        let bridge = makeBridge()
        var raised: [CompanionPendingPair] = []
        var resolved: [UUID] = []
        bridge.onPairRequest = { raised.append($0) }
        bridge.onPairRequestResolved = { resolved.append($0) }
        let denied = CompanionApprovalCode.newRequestID()
        _ = ask(bridge, id: denied)
        XCTAssertTrue(bridge.denyPairRequest(try XCTUnwrap(raised.last?.handle)))
        XCTAssertEqual(try approval(poll(bridge, denied)).state, .denied)
        XCTAssertFalse(bridge.approvePairRequest(try XCTUnwrap(raised.last?.handle)))

        let late = CompanionApprovalCode.newRequestID()
        _ = ask(bridge, id: late)
        now = now.addingTimeInterval(CompanionPairRequestQueue.lifetime + 1)
        bridge.expirePairRequests()
        XCTAssertEqual(resolved.count, 2, "an expired request's notification goes away")
        XCTAssertFalse(bridge.approvePairRequest(try XCTUnwrap(raised.last?.handle)))
        XCTAssertEqual(try approval(poll(bridge, late)).state, .expired)
        XCTAssertTrue(bridge.devices.devices.isEmpty)
    }

    func testMalformedRequestsAreRefused() throws {
        let bridge = makeBridge()
        XCTAssertEqual(response(ask(bridge, id: "short"))?.status, 400, "an id under 128 bits")
        XCTAssertEqual(response(ask(bridge, id: String(repeating: "a", count: 30), nonce: ""))?.status, 400)
        XCTAssertEqual(response(bridge.route(request("POST", "/v1/pair/request", body: ["deviceName": "W"]), remote: "b"))?.status, 400)
        XCTAssertEqual(response(poll(bridge, CompanionApprovalCode.newRequestID()))?.status, 404, "an unknown id")
        XCTAssertEqual(response(poll(bridge, "..%2F..%2Fstatus"))?.status, 404)
        XCTAssertEqual(response(bridge.route(request("DELETE", "/v1/pair/request/\(CompanionApprovalCode.newRequestID())"), remote: "b"))?.status, 405)
        XCTAssertEqual(response(bridge.route(request("GET", "/v1/pair/request"), remote: "b"))?.status, 405)
    }

    func testNamesAreCleaned() {
        XCTAssertEqual(CompanionBridge.displayName("  Wrist\nsecond line", kind: .watch), "Wrist")
        XCTAssertEqual(CompanionBridge.displayName("\u{202E}evil\u{0007}", kind: .watch), "evil")
        XCTAssertEqual(CompanionBridge.displayName("   ", kind: .watch), "Apple Watch")
        XCTAssertEqual(CompanionBridge.displayName(String(repeating: "x", count: 100), kind: .watch).count, 48)
    }

    func testRequestsAreRateLimitedPerHostAndOverallAndBounded() throws {
        let bridge = makeBridge()
        for _ in 0..<CompanionBridge.pairRequestLimit {
            XCTAssertEqual(response(ask(bridge, remote: "10.0.0.1"))?.status, 202)
        }
        XCTAssertEqual(response(ask(bridge, remote: "10.0.0.1"))?.status, 429, "per host")
        XCTAssertEqual(response(ask(bridge, remote: "10.0.0.2"))?.status, 202)
        XCTAssertEqual(response(ask(bridge, remote: "10.0.0.3"))?.status, 503, "at most four waiting")
        XCTAssertEqual(bridge.pendingPairRequests().count, CompanionPairRequestQueue.maxPending)
        var remaining = CompanionBridge.pairRequestGlobalLimit - CompanionBridge.pairRequestLimit - 2
        var host = 10
        while remaining > 0 {
            _ = ask(bridge, remote: "10.0.1.\(host)")
            host += 1
            remaining -= 1
        }
        XCTAssertEqual(response(ask(bridge, remote: "10.0.2.1"))?.status, 429, "overall")
        // A minute later the limits have reset; the waiting ones expire too.
        now = now.addingTimeInterval(CompanionPairRequestQueue.lifetime + 1)
        XCTAssertEqual(response(ask(bridge, remote: "10.0.0.1"))?.status, 202)
    }

    func testGuessingIdsIsRateLimited() {
        let bridge = makeBridge()
        var statuses: [Int] = []
        for _ in 0..<31 { statuses.append(response(poll(bridge, CompanionApprovalCode.newRequestID(), remote: "10.0.0.66"))?.status ?? 0) }
        XCTAssertEqual(statuses.prefix(30).allSatisfy { $0 == 404 }, true)
        XCTAssertEqual(statuses.last, 429)
    }

    func testStoppingTheBridgeDropsEveryRequest() throws {
        let bridge = makeBridge()
        var resolved: [UUID] = []
        bridge.onPairRequestResolved = { resolved.append($0) }
        let id = CompanionApprovalCode.newRequestID()
        _ = ask(bridge, id: id)
        bridge.stop()
        XCTAssertEqual(resolved.count, 1)
        XCTAssertTrue(bridge.pendingPairRequests().isEmpty)
        XCTAssertEqual(response(poll(bridge, id))?.status, 404)
    }

    func testThePendingRequestTurnsTheDotYellow() throws {
        let watch = CompanionDevice(id: UUID(), name: "Wrist", tokenHash: "x", createdAt: t0, lastSeenAt: t0, kind: .watch)
        let summary = try XCTUnwrap(CompanionConnectionSummary.make(
            enabled: true, runState: .running(port: 7860), devices: [watch], connected: [watch.id], presence: [:],
            pendingPairRequests: 1, now: t0
        ))
        XCTAssertEqual(summary.health, .degraded)
        XCTAssertEqual(summary.reason, .pairingRequest(1))
        XCTAssertEqual(summary.headline, "Pairing request")
        let two = try XCTUnwrap(CompanionConnectionSummary.make(
            enabled: true, runState: .running(port: 7860), devices: [], connected: [], presence: [:],
            pendingPairRequests: 2, now: t0
        ))
        XCTAssertEqual(two.headline, "2 pairing requests")
        let failed = try XCTUnwrap(CompanionConnectionSummary.make(
            enabled: true, runState: .failed("x"), devices: [], connected: [], presence: [:], pendingPairRequests: 1, now: t0
        ))
        XCTAssertEqual(failed.health, .failed, "a failed bridge stays red")
    }

    /// Allow and Deny straight from the notification banner.
    func testNotificationActionsAnswerTheRequest() throws {
        let bridge = makeBridge()
        var raised: [CompanionPendingPair] = []
        bridge.onPairRequest = { raised.append($0) }
        let allowID = CompanionApprovalCode.newRequestID(), denyID = CompanionApprovalCode.newRequestID()
        _ = ask(bridge, id: allowID)
        _ = ask(bridge, id: denyID, remote: "10.0.0.10")
        let allow = try XCTUnwrap(raised.first).handle.uuidString
        let deny = try XCTUnwrap(raised.last).handle.uuidString

        XCTAssertEqual(CompanionPairNotifications.handle(action: CompanionPairNotifications.allowAction, handle: allow, bridge: bridge), .approved)
        XCTAssertEqual(CompanionPairNotifications.handle(action: CompanionPairNotifications.allowAction, handle: allow, bridge: bridge), .stale,
                       "a second click does nothing")
        XCTAssertEqual(CompanionPairNotifications.handle(action: CompanionPairNotifications.denyAction, handle: deny, bridge: bridge), .denied)
        XCTAssertEqual(CompanionPairNotifications.handle(action: CompanionPairNotifications.allowAction, handle: deny, bridge: bridge), .stale,
                       "a denied request cannot be allowed afterwards")
        XCTAssertEqual(CompanionPairNotifications.handle(action: CompanionPairNotifications.allowAction, handle: "nonsense", bridge: bridge), .stale)
        XCTAssertEqual(try approval(poll(bridge, allowID)).state, .approved)
        XCTAssertEqual(try approval(poll(bridge, denyID, remote: "10.0.0.10")).state, .denied)

        let category = CompanionPairNotifications.notificationCategory()
        XCTAssertEqual(category.actions.map(\.identifier), [CompanionPairNotifications.allowAction, CompanionPairNotifications.denyAction])
        let body = CompanionPairNotifications.body(for: try XCTUnwrap(raised.first))
        XCTAssertTrue(body.contains(CompanionApprovalCode.grouped(try XCTUnwrap(raised.first).confirmationCode)))
        XCTAssertFalse(body.contains(allowID), "the request id is the watch's secret")
    }
}

// MARK: - End to end, over loopback

@MainActor
private final class Shown {
    var code: String?
}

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
final class CompanionAutoPairLoopbackTests: XCTestCase {
    private var offset: TimeInterval = 0

    private func startBridge() async throws -> (CompanionBridge, UInt16) {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.macName = "Loopback"
        bridge.clock = { [unowned self] in Date().addingTimeInterval(offset) }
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

    /// The scan, on a tiny injected host list: loopback is found, a host with
    /// nothing on the port is not.
    private func scan(port: UInt16, session: URLSession) async -> [CompanionFoundMac] {
        // 127.0.0.2 answers nothing on this port (connection refused), so it
        // is the "a machine, not the bridge" case.
        let plan = CompanionScanPlan(hosts: ["127.0.0.2", "127.0.0.1"], firstPort: port, otherPorts: [])
        return await CompanionScanner.live(plan: plan, session: session, timeout: 2, concurrency: 4).run()
    }

    func testScanRequestAllowStreamGreen() async throws {
        let (bridge, port) = try await startBridge()
        defer { bridge.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let found = await scan(port: port, session: session)
        let mac = try XCTUnwrap(found.first)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(mac.macID, bridge.macID)
        XCTAssertEqual(mac.macName, "Loopback")
        XCTAssertEqual(mac.host, "127.0.0.1")
        XCTAssertTrue(mac.supportsApproval)

        // The watch asks; the Mac shows the request with the same code.
        var raised: [CompanionPendingPair] = []
        bridge.onPairRequest = { raised.append($0) }
        var flow = CompanionApprovalFlow(host: mac.host, port: mac.port, deviceName: "Gök’s Watch")
        flow.pollInterval = 0.05
        let runner = flow
        let shown = Shown()
        let task = Task { @MainActor in
            try await runner.run(session: session) { pending in
                await MainActor.run { shown.code = pending.confirmationCode }
            }
        }
        try await waitUntil { !raised.isEmpty && shown.code != nil }
        XCTAssertEqual(raised.first?.confirmationCode, flow.confirmationCode)
        XCTAssertEqual(shown.code, flow.confirmationCode, "both screens show one code")
        XCTAssertEqual(bridge.connectionSummary(enabled: true)?.reason, .pairingRequest(1), "the dot is yellow: Pairing request")

        // Allow, as the notification or the popover would.
        XCTAssertTrue(bridge.approvePairRequest(try XCTUnwrap(raised.first?.handle)))
        let answer = try await task.value
        XCTAssertEqual(answer.state, .approved)
        let pairing = try XCTUnwrap(answer.pairing)
        XCTAssertEqual(bridge.devices.devices.map(\.kind), [.watch])
        XCTAssertEqual(bridge.devices.devices.first?.name, "Gök’s Watch")

        // Polling again gets nothing more.
        let replay = try await CompanionBridgeClient.approvalStatus(host: mac.host, port: mac.port, requestID: flow.requestID, session: session)
        XCTAssertEqual(replay.state, .consumed)
        XCTAssertNil(replay.pairing)

        // The watch's client loop connects with the token and gets an event.
        let store = MemoryStorage()
        store.token = pairing.token
        store.pairing = CompanionPairedMac(macID: pairing.macID, deviceID: pairing.deviceID, macName: pairing.macName,
                                           lastHost: mac.host, lastPort: mac.port, localHostName: pairing.localHostName)
        let link = CompanionLink(clientKind: CompanionWire.clientWatch, storage: store.storage, session: session,
                                 portRange: port...port)
        var received: [CompanionEvent] = []
        link.onEvent = { received.append($0) }
        link.presence = { CompanionPresence(watchPaired: nil, watchAppInstalled: nil, watchReachable: nil, appState: .watchDirect) }
        link.start()
        defer { link.stop() }
        let deviceID = try XCTUnwrap(UUID(uuidString: pairing.deviceID))
        try await waitUntil { link.isConnected && bridge.presence[deviceID]?.presence.appState == .watchDirect }
        bridge.publishTest()
        try await waitUntil { received.contains { $0.kind == .test } }
        let summary = try XCTUnwrap(bridge.connectionSummary(enabled: true))
        XCTAssertEqual(summary.health, .good)
        XCTAssertEqual(summary.headline, "Watch connected directly")
    }

    func testDeniedOnTheMac() async throws {
        let (bridge, port) = try await startBridge()
        defer { bridge.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var raised: [CompanionPendingPair] = []
        bridge.onPairRequest = { raised.append($0) }
        var flow = CompanionApprovalFlow(host: "127.0.0.1", port: port, deviceName: "Wrist")
        flow.pollInterval = 0.05
        let runner = flow
        let task = Task { @MainActor in try await runner.run(session: session) }
        try await waitUntil { !raised.isEmpty }
        XCTAssertTrue(bridge.denyPairRequest(try XCTUnwrap(raised.first?.handle)))
        let answer = try await task.value
        XCTAssertEqual(answer.state, .denied)
        XCTAssertNil(answer.pairing)
        XCTAssertTrue(bridge.devices.devices.isEmpty)
        XCTAssertEqual(bridge.connectionSummary(enabled: true)?.reason, .pairingNeeded, "the dot no longer asks")
    }

    func testNobodyAnswers() async throws {
        let (bridge, port) = try await startBridge()
        defer { bridge.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var raised: [CompanionPendingPair] = []
        bridge.onPairRequest = { raised.append($0) }
        var flow = CompanionApprovalFlow(host: "127.0.0.1", port: port, deviceName: "Wrist")
        flow.pollInterval = 0.05
        let runner = flow
        let task = Task { @MainActor in try await runner.run(session: session) }
        try await waitUntil { !raised.isEmpty }
        // Two minutes pass on the Mac's clock.
        offset = CompanionPairRequestQueue.lifetime + 1
        let answer = try await task.value
        XCTAssertEqual(answer.state, .expired)
        XCTAssertFalse(bridge.approvePairRequest(try XCTUnwrap(raised.first?.handle)), "too late to allow")
        XCTAssertTrue(bridge.devices.devices.isEmpty)
    }
}

// MARK: - Settings row render

/// The settings page's request row, drawn offscreen at a narrow and a wide
/// width. Set `UNCOIL_COMPANION_SAMPLE_DIR` to write the PNGs.
@MainActor
final class CompanionPairRequestRowRenderTests: XCTestCase {
    func testTheRowFitsWithoutClipping() throws {
        let requests = [
            CompanionPairRequestDisplay(id: UUID(), deviceName: "Gökhan’s Apple Watch", kind: .watch, code: "4829",
                                        expiresAt: t0.addingTimeInterval(97)),
            CompanionPairRequestDisplay(id: UUID(), deviceName: "Gökhan’s Apple Watch Ultra 2 (titanium, the one at the studio desk)",
                                        kind: .watch, code: "0071", expiresAt: t0.addingTimeInterval(5)),
        ]
        for width in [CGFloat(460), 640] {
            let view = VStack(alignment: .leading, spacing: 10) {
                ForEach(requests) { CompanionPairRequestRow(request: $0, now: t0, approve: {}, deny: {}) }
            }
            .padding(12)
            .frame(width: width)
            .background(Theme.panel)
            let height = RowHeight.measure(view, width: width)
            XCTAssertLessThan(height, 160, "two rows stay two lines each")
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            XCTAssertEqual(host.fittingSize.width, width, accuracy: 0.5, "content wider than the row")
            if let directory = ProcessInfo.processInfo.environment["UNCOIL_COMPANION_SAMPLE_DIR"] {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("settings-pairing-request-\(Int(width)).png"))
            }
        }
    }
}
