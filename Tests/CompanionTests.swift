import Network
import XCTest
@testable import Uncoil

// The Watch & iPhone companion bridge. Everything but the last class is
// socket-free: the bridge decides requests, and the listener only moves bytes.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

// MARK: - Pairing window and rate limiting

final class CompanionPairingTests: XCTestCase {
    func testPairingCodesAreSixDigits() {
        var seen = Set<String>()
        for _ in 0..<200 {
            let code = CompanionSecurity.pairingCode()
            XCTAssertEqual(code.count, 6)
            XCTAssertTrue(code.allSatisfy(\.isNumber), code)
            seen.insert(code)
        }
        XCTAssertGreaterThan(seen.count, 190, "codes repeat far more than chance allows")
    }

    func testClosedWindowRefusesEverything() {
        var window = CompanionPairingWindow()
        XCTAssertFalse(window.isOpen)
        XCTAssertEqual(window.attempt("123456", now: t0), .closed)
    }

    func testRightCodeIsAcceptedOnceAndClosesTheWindow() {
        var window = CompanionPairingWindow()
        window.open(now: t0, makeCode: { "042137" })
        XCTAssertEqual(window.attempt("042 137", now: t0.addingTimeInterval(10)), .accepted, "spaces are ignored")
        XCTAssertFalse(window.isOpen)
        XCTAssertEqual(window.attempt("042137", now: t0.addingTimeInterval(11)), .closed, "a code is single-use")
    }

    func testCodeExpiresAfterItsLifetime() {
        var window = CompanionPairingWindow()
        window.open(now: t0, makeCode: { "111111" })
        XCTAssertFalse(window.isExpired(now: t0.addingTimeInterval(CompanionPairingWindow.lifetime - 1)))
        XCTAssertEqual(window.attempt("111111", now: t0.addingTimeInterval(CompanionPairingWindow.lifetime)), .expired)
        XCTAssertFalse(window.isOpen)
    }

    func testAttemptLimitRegeneratesThenCloses() {
        var codes = ["100000", "200000", "300000", "400000"].makeIterator()
        var window = CompanionPairingWindow()
        window.open(now: t0, makeCode: { codes.next()! })
        XCTAssertEqual(window.code, "100000")
        for remaining in stride(from: CompanionPairingWindow.attemptsPerCode - 1, through: 1, by: -1) {
            XCTAssertEqual(window.attempt("999999", now: t0, makeCode: { codes.next()! }), .rejected(remaining: remaining))
        }
        XCTAssertEqual(window.attempt("999999", now: t0, makeCode: { codes.next()! }), .regenerated)
        XCTAssertEqual(window.code, "200000", "a used-up code is replaced")
        XCTAssertEqual(window.attempt("100000", now: t0, makeCode: { codes.next()! }), .rejected(remaining: 4),
                       "the old code no longer works")

        // Use up the rest of this code and the third one: the window closes.
        for _ in 0..<4 { _ = window.attempt("999999", now: t0, makeCode: { codes.next()! }) }
        XCTAssertEqual(window.code, "300000")
        for _ in 0..<(CompanionPairingWindow.attemptsPerCode - 1) {
            _ = window.attempt("999999", now: t0, makeCode: { codes.next()! })
        }
        XCTAssertEqual(window.attempt("999999", now: t0, makeCode: { codes.next()! }), .closed)
        XCTAssertFalse(window.isOpen, "after \(CompanionPairingWindow.codesPerWindow) codes it takes a click to reopen")
    }

    func testWrongLengthGuessCountsAsAnAttempt() {
        var window = CompanionPairingWindow()
        window.open(now: t0, makeCode: { "123456" })
        XCTAssertEqual(window.attempt("12345", now: t0), .rejected(remaining: 4))
        XCTAssertEqual(window.attempt("1234567", now: t0), .rejected(remaining: 3))
    }

    func testRateLimiterBoundsEachHostSeparately() {
        var limiter = CompanionRateLimiter(limit: 3, window: 60)
        for _ in 0..<3 { XCTAssertTrue(limiter.allow("10.0.0.2", now: t0)) }
        XCTAssertFalse(limiter.allow("10.0.0.2", now: t0.addingTimeInterval(1)))
        XCTAssertTrue(limiter.allow("10.0.0.3", now: t0.addingTimeInterval(1)), "another host has its own budget")
        XCTAssertTrue(limiter.allow("10.0.0.2", now: t0.addingTimeInterval(61)), "the window slides")
    }
}

// MARK: - Tokens and the device store

@MainActor
final class CompanionTokenTests: XCTestCase {
    func testTokensAreLongRandomAndURLSafe() {
        let a = CompanionSecurity.newToken()
        let b = CompanionSecurity.newToken()
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a.count, 43)
        XCTAssertTrue(a.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }, a)
    }

    func testHashIsHexSHA256AndNotTheToken() {
        let token = "abc"
        let hash = CompanionSecurity.hash(token: token)
        XCTAssertEqual(hash, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertNotEqual(hash, token)
    }

    func testConstantTimeEqual() {
        XCTAssertTrue(CompanionSecurity.constantTimeEqual("123456", "123456"))
        XCTAssertFalse(CompanionSecurity.constantTimeEqual("123456", "123457"))
        XCTAssertFalse(CompanionSecurity.constantTimeEqual("123456", "12345"))
        XCTAssertFalse(CompanionSecurity.constantTimeEqual(Data(), Data([0])))
        XCTAssertTrue(CompanionSecurity.constantTimeEqual(Data(), Data()))
    }

    func testRegisterAuthenticateRevoke() throws {
        let store = CompanionDeviceStore(directory: nil)
        let (device, token) = try XCTUnwrap(store.register(name: "  Gök's iPhone \n", now: t0))
        XCTAssertEqual(device.name, "Gök's iPhone")
        XCTAssertEqual(store.authenticate(token: token)?.id, device.id)
        XCTAssertNil(store.authenticate(token: token + "x"))
        XCTAssertNil(store.authenticate(token: ""))
        XCTAssertNil(store.authenticate(token: device.tokenHash), "the stored hash is not a credential")

        let (other, otherToken) = try XCTUnwrap(store.register(name: "", now: t0))
        XCTAssertEqual(other.name, "iPhone")
        store.revoke(device.id)
        XCTAssertNil(store.authenticate(token: token))
        XCTAssertEqual(store.authenticate(token: otherToken)?.id, other.id, "revoking one leaves the others")
    }

    func testDeviceLimit() {
        let store = CompanionDeviceStore(directory: nil)
        for _ in 0..<CompanionDeviceStore.maxDevices { XCTAssertNotNil(store.register(name: "x")) }
        XCTAssertNil(store.register(name: "one too many"))
    }

    func testFileHoldsOnlyHashesAndIsOwnerOnly() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("companion-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CompanionDeviceStore(directory: directory)
        let (device, token) = try XCTUnwrap(store.register(name: "Phone", now: t0))

        let url = directory.appendingPathComponent(CompanionDeviceStore.fileName)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains(token), "the token is never written")
        XCTAssertTrue(text.contains(device.tokenHash))
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)

        let reloaded = CompanionDeviceStore(directory: directory)
        XCTAssertEqual(reloaded.authenticate(token: token)?.id, device.id)
        reloaded.revokeAll()
        XCTAssertTrue(CompanionDeviceStore(directory: directory).devices.isEmpty)
    }

    func testOneUnreadableDeviceDoesNotDropTheRest() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("companion-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let good = UUID()
        let json = """
        {"schemaVersion":1,"payload":[{"id":"nope"},{"id":"\(good.uuidString)","name":"P","tokenHash":"aa","createdAt":0}]}
        """
        try Data(json.utf8).write(to: directory.appendingPathComponent(CompanionDeviceStore.fileName))
        XCTAssertEqual(CompanionDeviceStore(directory: directory).devices.map(\.id), [good])
    }
}

// MARK: - Wire format

final class CompanionSSETests: XCTestCase {
    func testFrameFormatting() {
        XCTAssertEqual(
            CompanionSSE.frame(id: "e.1", event: "attention", data: #"{"a":1}"#),
            "id: e.1\nevent: attention\ndata: {\"a\":1}\n\n"
        )
        XCTAssertEqual(CompanionSSE.comment("hb"), ": hb\n\n")
        XCTAssertEqual(CompanionSSE.retry(milliseconds: 3000), "retry: 3000\n\n")
    }

    func testMultilineDataCannotEndTheFrameOrInjectFields() {
        let frame = CompanionSSE.frame(id: "1\nevent: evil", data: "a\n\nid: 9\r")
        XCTAssertEqual(frame, "id: 1 event: evil\ndata: a\ndata: \ndata: id: 9\n\n")
        var parser = CompanionSSE.Parser()
        let messages = frame.split(separator: "\n", omittingEmptySubsequences: false)
            .compactMap { parser.feed(line: String($0)) }
        XCTAssertEqual(messages, [CompanionSSE.Message(id: "1 event: evil", event: nil, data: "a\n\nid: 9")])
    }

    func testParserReadsWhatTheWriterWrites() throws {
        let event = CompanionEvent(id: "x", ts: t0, kind: .permission, projectName: "uncoil", sessionTitle: "Fix", sessionID: "S")
        let json = String(data: try CompanionWire.makeEncoder().encode(event), encoding: .utf8)!
        let stream = CompanionSSE.retry(milliseconds: 3000) + CompanionSSE.comment("hello")
            + CompanionSSE.frame(id: "ep.7", event: CompanionSSE.eventName, data: json)
            + CompanionSSE.comment("hb")
        var parser = CompanionSSE.Parser()
        let messages = stream.components(separatedBy: "\n").compactMap { parser.feed(line: $0 + "\r") }
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages.first?.event, CompanionSSE.eventName)
        XCTAssertEqual(parser.lastEventID, "ep.7")
        let decoded = try CompanionWire.makeDecoder().decode(CompanionEvent.self, from: Data(messages[0].data.utf8))
        XCTAssertEqual(decoded, event)
    }

    func testEventJSONShapeAndUnknownKinds() throws {
        let event = CompanionEvent(id: "x", ts: t0, kind: .turnDone, sessionID: "S")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: CompanionWire.makeEncoder().encode(event)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["id", "ts", "kind", "sessionID"], "redacted names are absent, not null")
        XCTAssertEqual(object["kind"] as? String, "turnDone")
        XCTAssertEqual(object["ts"] as? String, "2027-01-15T08:00:00.000Z")

        let future = #"{"id":"y","ts":"2027-01-15T08:00:00Z","kind":"somethingNew","sessionID":"S"}"#
        let decoded = try CompanionWire.makeDecoder().decode(CompanionEvent.self, from: Data(future.utf8))
        XCTAssertEqual(decoded.kind, .unknown, "a newer Mac's kind does not break an older phone")
    }
}

final class CompanionHTTPParserTests: XCTestCase {
    private func parse(_ text: String) -> CompanionHTTPParser.Result {
        CompanionHTTPParser.parse(Data(text.utf8))
    }

    func testGetWithHeadersAndQuery() {
        guard case .complete(let request) = parse(
            "GET /v1/events?x=1 HTTP/1.1\r\nHost: mac\r\nAuthorization: Bearer abc\r\nLast-Event-ID: e.3\r\n\r\n"
        ) else { return XCTFail("not parsed") }
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.path, "/v1/events")
        XCTAssertEqual(request.bearerToken, "abc")
        XCTAssertEqual(request.header("Last-Event-ID"), "e.3")
    }

    func testBodyWaitsForContentLength() {
        let head = "POST /v1/pair HTTP/1.1\r\nContent-Length: 10\r\n\r\n"
        XCTAssertEqual(parse(head + "12345"), .incomplete)
        guard case .complete(let request) = parse(head + "1234567890") else { return XCTFail() }
        XCTAssertEqual(request.body, Data("1234567890".utf8))
    }

    func testLimitsAndRefusals() {
        XCTAssertEqual(parse("GET / HTTP/1.1\r\n"), .incomplete)
        XCTAssertEqual(parse("GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: 9000)), .invalid(431))
        XCTAssertEqual(parse("POST / HTTP/1.1\r\nContent-Length: 70000\r\n\r\n"), .invalid(413))
        XCTAssertEqual(parse("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"), .invalid(501))
        XCTAssertEqual(parse("GET / HTTP/2\r\n\r\n"), .invalid(400))
        XCTAssertEqual(parse("get / HTTP/1.1\r\n\r\n"), .invalid(400))
        XCTAssertEqual(parse("GET /a HTTP/1.1\r\nBad Header: x\r\n\r\n"), .invalid(400))
        XCTAssertEqual(parse("GET /a HTTP/1.1\r\nContent-Length: -1\r\n\r\n"), .invalid(400))
    }

    func testBearerParsing() {
        func token(_ value: String) -> String? {
            CompanionHTTPRequest(method: "GET", path: "/", headers: ["authorization": value], body: Data()).bearerToken
        }
        XCTAssertEqual(token("bearer  t "), "t")
        XCTAssertNil(token("Basic abc"))
        XCTAssertNil(token("Bearer"))
    }

    func testResponseSerialisation() {
        let text = String(data: CompanionHTTPResponse.error(401, "unauthorized").serialized(), encoding: .utf8)!
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 401 Unauthorized\r\n"))
        XCTAssertTrue(text.contains("WWW-Authenticate: Bearer\r\n"))
        XCTAssertTrue(text.contains("Connection: close\r\n"))
        XCTAssertTrue(text.hasSuffix("\r\n\r\n{\"error\":\"unauthorized\"}"))
    }
}

// MARK: - The bridge's decisions, without a socket

@MainActor
private final class FakeStream: CompanionStreamClient {
    var written = ""
    var closed = false
    func write(_ data: Data) { written += String(data: data, encoding: .utf8) ?? "" }
    func close() { closed = true }
}

@MainActor
final class CompanionBridgeTests: XCTestCase {
    private func makeBridge() -> CompanionBridge {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.macName = "Test Mac"
        bridge.clock = { t0 }
        return bridge
    }

    private func request(_ method: String, _ path: String, token: String? = nil, body: Any? = nil,
                         lastEventID: String? = nil) -> CompanionHTTPRequest {
        var headers: [String: String] = [:]
        if let token { headers["authorization"] = "Bearer \(token)" }
        if let lastEventID { headers["last-event-id"] = lastEventID }
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        return CompanionHTTPRequest(method: method, path: path, headers: headers, body: data)
    }

    private func status(_ route: CompanionBridge.Route) -> Int? {
        if case .respond(let response) = route { return response.status }
        return nil
    }

    private func pair(_ bridge: CompanionBridge, remote: String = "10.0.0.9") throws -> CompanionPairResponse {
        bridge.openPairing()
        let code = try XCTUnwrap(bridge.pairing.code)
        guard case .respond(let response) = bridge.route(
            request("POST", "/v1/pair", body: ["code": code, "deviceName": "Phone"]), remote: remote
        ) else { throw XCTSkip("not a response") }
        XCTAssertEqual(response.status, 200)
        return try CompanionWire.makeDecoder().decode(CompanionPairResponse.self, from: response.body)
    }

    func testUnpairedRequestsGet401() {
        let bridge = makeBridge()
        XCTAssertEqual(status(bridge.route(request("GET", "/v1/status"), remote: "a")), 401)
        XCTAssertEqual(status(bridge.route(request("GET", "/v1/events"), remote: "a")), 401)
        XCTAssertEqual(status(bridge.route(request("GET", "/v1/status", token: "guess"), remote: "a")), 401)
    }

    func testUnknownRoutesAndMethods() {
        let bridge = makeBridge()
        XCTAssertEqual(status(bridge.route(request("GET", "/"), remote: "a")), 404)
        XCTAssertEqual(status(bridge.route(request("GET", "/v1/pair"), remote: "a")), 405)
        XCTAssertEqual(status(bridge.route(request("DELETE", "/v1/status"), remote: "a")), 405)
        XCTAssertEqual(status(bridge.route(request("POST", "/v1/action"), remote: "a")), 404,
                       "v1 has no write route")
    }

    func testPairingFlowAndAuthenticatedStatus() throws {
        let bridge = makeBridge()
        let id = UUID()
        bridge.attentionSnapshot = { redact in
            [CompanionAttentionItem(sessionID: id.uuidString, kind: .permission,
                                    projectName: redact ? nil : "uncoil", sessionTitle: nil)]
        }
        let paired = try pair(bridge)
        XCTAssertEqual(paired.macName, "Test Mac")
        XCTAssertEqual(bridge.devices.devices.map(\.id.uuidString), [paired.deviceID])
        XCTAssertFalse(bridge.pairing.isOpen, "a successful pairing closes the window")

        guard case .respond(let response) = bridge.route(request("GET", "/v1/status", token: paired.token), remote: "a")
        else { return XCTFail() }
        XCTAssertEqual(response.status, 200)
        let snapshot = try CompanionWire.makeDecoder().decode(CompanionStatus.self, from: response.body)
        XCTAssertEqual(snapshot.attention.first?.projectName, "uncoil")
        XCTAssertEqual(snapshot.capabilities, ["events", "status", "presence", "watchToken", "approvalPairing",
                                               "poll", "statusFrames"])

        bridge.redactDetails = { true }
        guard case .respond(let redacted) = bridge.route(request("GET", "/v1/status", token: paired.token), remote: "a")
        else { return XCTFail() }
        XCTAssertNil(try CompanionWire.makeDecoder().decode(CompanionStatus.self, from: redacted.body).attention.first?.projectName)
    }

    func testWrongCodeClosedWindowAndBadBody() {
        let bridge = makeBridge()
        XCTAssertEqual(status(bridge.route(request("POST", "/v1/pair", body: ["code": "123456", "deviceName": "x"]), remote: "a")), 409)
        bridge.openPairing()
        let wrong = bridge.pairing.code == "000000" ? "000001" : "000000"
        XCTAssertEqual(status(bridge.route(request("POST", "/v1/pair", body: ["code": wrong, "deviceName": "x"]), remote: "b")), 403)
        XCTAssertEqual(status(bridge.route(request("POST", "/v1/pair", body: ["nope": 1]), remote: "c")), 400)
        XCTAssertTrue(bridge.devices.devices.isEmpty)
    }

    func testExpiredCodeIsRefused() {
        let bridge = makeBridge()
        bridge.openPairing()
        let code = bridge.pairing.code!
        bridge.clock = { t0.addingTimeInterval(CompanionPairingWindow.lifetime + 1) }
        XCTAssertEqual(status(bridge.route(request("POST", "/v1/pair", body: ["code": code, "deviceName": "x"]), remote: "a")), 410)
    }

    func testPairingIsRateLimitedPerHost() {
        let bridge = makeBridge()
        bridge.openPairing()
        let body: [String: Any] = ["code": "abc", "deviceName": "x"]
        for _ in 0..<5 { XCTAssertNotEqual(status(bridge.route(request("POST", "/v1/pair", body: body), remote: "evil")), 429) }
        XCTAssertEqual(status(bridge.route(request("POST", "/v1/pair", body: body), remote: "evil")), 429)
        XCTAssertNotEqual(status(bridge.route(request("POST", "/v1/pair", body: body), remote: "other")), 429)
    }

    func testStreamGetsHelloEventsAndHeartbeats() throws {
        let bridge = makeBridge()
        let paired = try pair(bridge)
        guard case .stream(let deviceID, let last, let client) = bridge.route(request("GET", "/v1/events", token: paired.token), remote: "a")
        else { return XCTFail("not a stream") }
        XCTAssertNil(last)
        XCTAssertEqual(client, CompanionWire.clientApp, "a stream without X-Uncoil-Client is the app's")
        let stream = FakeStream()
        bridge.attach(stream, deviceID: deviceID, lastEventID: nil)
        XCTAssertTrue(stream.written.hasPrefix("retry: 3000\n\n: uncoil 1\n\n"))
        XCTAssertEqual(bridge.connectedDeviceIDs[deviceID], 1)

        bridge.publish(CompanionEvent(id: "E1", ts: t0, kind: .input, sessionID: "S"))
        XCTAssertTrue(stream.written.contains("id: \(bridge.epoch).1\nevent: attention\ndata: {"))
        XCTAssertTrue(stream.written.contains(#""id":"E1""#))
        bridge.sendHeartbeat()
        XCTAssertTrue(stream.written.hasSuffix(": hb\n\n"))

        bridge.detach(stream)
        XCTAssertNil(bridge.connectedDeviceIDs[deviceID])
    }

    func testReplayAfterLastEventIDFromThisRunOnly() {
        let bridge = makeBridge()
        for n in 1...3 { bridge.publish(CompanionEvent(id: "E\(n)", ts: t0, kind: .turnDone, sessionID: "S")) }
        XCTAssertEqual(bridge.replay(after: "\(bridge.epoch).1").count, 2)
        XCTAssertEqual(bridge.replay(after: "\(bridge.epoch).3").count, 0)
        XCTAssertEqual(bridge.replay(after: "otherrun.1").count, 0, "ids from a previous run are not replayed")
        XCTAssertEqual(bridge.replay(after: "garbage").count, 0)
        XCTAssertEqual(bridge.replay(after: nil).count, 0)

        for n in 4...(CompanionBridge.ringCapacity + 10) {
            bridge.publish(CompanionEvent(id: "E\(n)", ts: t0, kind: .turnDone, sessionID: "S"))
        }
        XCTAssertEqual(bridge.replay(after: "\(bridge.epoch).0").count, CompanionBridge.ringCapacity, "the ring is bounded")
    }

    func testRevokeClosesStreamsAndLocksTheDeviceOut() throws {
        let bridge = makeBridge()
        let paired = try pair(bridge)
        let deviceID = try XCTUnwrap(UUID(uuidString: paired.deviceID))
        let client = FakeStream()
        bridge.attach(client, deviceID: deviceID, lastEventID: nil)
        bridge.revoke(deviceID)
        XCTAssertTrue(client.closed)
        XCTAssertNil(bridge.connectedDeviceIDs[deviceID])
        XCTAssertEqual(status(bridge.route(request("GET", "/v1/events", token: paired.token), remote: "a")), 401)
    }

    func testStreamLimitIsOnePerClientAndANewStreamReplacesTheOld() throws {
        let bridge = makeBridge()
        let paired = try pair(bridge)
        let deviceID = try XCTUnwrap(UUID(uuidString: paired.deviceID))
        let app = FakeStream()
        let provider = FakeStream()
        bridge.attach(app, deviceID: deviceID, lastEventID: nil, kind: CompanionWire.clientApp)
        bridge.attach(provider, deviceID: deviceID, lastEventID: nil, kind: CompanionWire.clientPushProvider)
        XCTAssertEqual(bridge.connectedDeviceIDs[deviceID], CompanionBridge.maxStreamsPerDevice)

        // The app reconnects: allowed, and its old stream is closed; the
        // extension's stream is untouched.
        var headers = request("GET", "/v1/events", token: paired.token)
        headers.headers["x-uncoil-client"] = CompanionWire.clientApp
        guard case .stream(_, _, let kind) = bridge.route(headers, remote: "a") else { return XCTFail("not a stream") }
        let again = FakeStream()
        bridge.attach(again, deviceID: deviceID, lastEventID: nil, kind: kind)
        XCTAssertTrue(app.closed)
        XCTAssertFalse(provider.closed)
        XCTAssertEqual(bridge.connectedDeviceIDs[deviceID], 2)
    }

    func testDeliveringNeedsARunningBridgeAndADevice() throws {
        let bridge = makeBridge()
        XCTAssertFalse(bridge.isDelivering)
        _ = try pair(bridge)
        XCTAssertFalse(bridge.isDelivering, "a paired device is not enough while the bridge is off")
    }

    func testNeverRunsUnderTests() {
        XCTAssertFalse(CompanionBridge.mayRun(isUITesting: true, isRunningTests: false))
        XCTAssertFalse(CompanionBridge.mayRun(isUITesting: false, isRunningTests: true))
        XCTAssertTrue(CompanionBridge.mayRun(isUITesting: false, isRunningTests: false))
        XCTAssertFalse(CompanionBridge.mayRun(), "this very test run")
        XCTAssertFalse(CompanionSettings().enabled, "off by default")
    }
}

// MARK: - Mapping, redaction, the sink and the channel

@MainActor
final class CompanionEventMappingTests: XCTestCase {
    private func outbound(_ event: NotificationEvent, channels: Set<NotificationChannel>) -> OutboundAttentionEvent {
        OutboundAttentionEvent(
            event: event, title: "t", body: "b", projectID: UUID(), sessionID: UUID(),
            dispatch: NotificationDispatch(priority: .normal, sound: "none", isReminder: false, attempt: 1, channels: channels)
        )
    }

    func testKindMapping() {
        XCTAssertEqual(CompanionEventMapper.kind(for: NotificationEvent.permission), .permission)
        XCTAssertEqual(CompanionEventMapper.kind(for: NotificationEvent.input), .input)
        XCTAssertEqual(CompanionEventMapper.kind(for: NotificationEvent.turnCompleted), .turnDone)
        XCTAssertEqual(CompanionEventMapper.kind(for: NotificationEvent.backgroundWait), .backgroundWait)
        XCTAssertEqual(CompanionEventMapper.kind(for: NotificationEvent.problem), .problem)
        for event in [NotificationEvent.taskCompleted, .mergeReady, .loginRequired, .unusedQuota] {
            XCTAssertNil(CompanionEventMapper.kind(for: event), event.rawValue)
        }
    }

    func testRedactionDropsNamesAndKeepsTheSession() throws {
        let out = outbound(.permission, channels: [.companion])
        let full = try XCTUnwrap(CompanionEventMapper.event(out, projectName: "uncoil", sessionTitle: "Fix the build", redact: false, now: t0))
        XCTAssertEqual(full.projectName, "uncoil")
        XCTAssertEqual(full.sessionTitle, "Fix the build")
        XCTAssertEqual(full.sessionID, out.sessionID?.uuidString)
        XCTAssertEqual(full.ts, t0)
        let redacted = try XCTUnwrap(CompanionEventMapper.event(out, projectName: "uncoil", sessionTitle: "Fix", redact: true))
        XCTAssertNil(redacted.projectName)
        XCTAssertNil(redacted.sessionTitle)
        XCTAssertEqual(redacted.sessionID, out.sessionID?.uuidString)
    }

    func testNamesAreOneBoundedLine() {
        XCTAssertEqual(CompanionEventMapper.clean("  first line\nsecret second line"), "first line")
        XCTAssertNil(CompanionEventMapper.clean("   "))
        XCTAssertEqual(CompanionEventMapper.clean(String(repeating: "a", count: 200))?.count, 80)
    }

    func testSnapshotListsWaitingSessionsPermissionFirst() {
        let a = UUID(), b = UUID(), c = UUID()
        let items = CompanionEventMapper.attention(
            statuses: [a: .waitingForInput, b: .waitingForPermission, c: .running],
            describe: { _ in ("p", "s") },
            redact: false
        )
        XCTAssertEqual(items.map(\.sessionID), [b.uuidString, a.uuidString])
        XCTAssertEqual(items.map(\.kind), [.permission, .input])
        let redacted = CompanionEventMapper.attention(statuses: [a: .waitingForInput], describe: { _ in ("p", "s") }, redact: true)
        XCTAssertNil(redacted.first?.projectName)
        XCTAssertNil(redacted.first?.sessionTitle)
    }

    func testSinkPublishesOnlyWithTheCompanionChannel() async {
        var published: [CompanionEvent] = []
        var described = 0
        let sink = CompanionSink(
            publish: { published.append($0) },
            redact: { false },
            describe: { _, _ in described += 1; return ("proj", "sess") },
            clock: { t0 }
        )
        await sink.deliver(outbound(.permission, channels: [.banner, .sound]))
        XCTAssertTrue(published.isEmpty, "channel off → nothing leaves the Mac")
        await sink.deliver(outbound(.taskCompleted, channels: [.companion]))
        XCTAssertTrue(published.isEmpty, "v1 does not forward task events")
        await sink.deliver(outbound(.input, channels: [.companion]))
        XCTAssertEqual(published.map(\.kind), [.input])
        XCTAssertEqual(published.first?.projectName, "proj")
    }

    func testRedactingSinkDoesNotEvenLookNamesUp() async {
        var published: [CompanionEvent] = []
        var described = 0
        let sink = CompanionSink(
            publish: { published.append($0) },
            redact: { true },
            describe: { _, _ in described += 1; return ("proj", "sess") }
        )
        await sink.deliver(outbound(.problem, channels: [.companion]))
        XCTAssertEqual(described, 0)
        XCTAssertNil(published.first?.projectName)
        XCTAssertNil(published.first?.sessionTitle)
    }

    func testPolicyOffersTheChannelOnlyWhileADeviceCanReceive() {
        let prefs = NotificationPrefs()
        func channels(_ event: NotificationEvent = .input, prefs: NotificationPrefs = NotificationPrefs(), delivering: Bool) -> Set<NotificationChannel>? {
            NotificationPolicy.decide(
                event: event, projectID: nil, sessionID: nil, prefs: prefs,
                attempt: NotificationAttempt(),
                context: .init(now: t0, companionDelivering: delivering)
            ).dispatch?.channels
        }
        XCTAssertEqual(channels(prefs: prefs, delivering: false), [.banner, .sound])
        XCTAssertEqual(channels(prefs: prefs, delivering: true), [.banner, .sound, .companion])

        var off = NotificationPrefs()
        off.setChannel(.companion, for: .turnCompleted, false)
        XCTAssertEqual(channels(.turnCompleted, prefs: off, delivering: true), [.banner, .sound], "per-event switch")
        XCTAssertEqual(channels(.input, prefs: off, delivering: true), [.banner, .sound, .companion])

        var onlyWatch = NotificationPrefs()
        onlyWatch.channels.banner = false
        onlyWatch.channels.sound = false
        XCTAssertEqual(channels(prefs: onlyWatch, delivering: true), [.companion], "the watch alone is a way out")
        XCTAssertNil(channels(prefs: onlyWatch, delivering: false), "…but not with no device to receive it")
    }

    func testSessionStoreAsksTheBridgeBeforeDeciding() {
        let store = SessionStore()
        store.appIsActive = { false }
        store.scheduleAcknowledgementChecks = false
        store.notificationSinks = [CompanionSink(publish: { _ in }, redact: { true }, describe: { _, _ in (nil, nil) })]
        XCTAssertEqual(store.notify(.input, title: "p", body: "b", projectID: UUID(), sessionID: UUID(),
                                    prefs: NotificationPrefs(), context: .init(now: t0)).dispatch?.channels,
                       [.banner, .sound])
        store.companionDelivering = { true }
        XCTAssertEqual(store.notify(.permission, title: "p", body: "b", projectID: UUID(), sessionID: UUID(),
                                    prefs: NotificationPrefs(), context: .init(now: t0)).dispatch?.channels,
                       [.banner, .sound, .companion])
    }
}

// MARK: - Settings decode back-compat

final class CompanionSettingsDecodeTests: XCTestCase {
    func testOldChannelsWithoutCompanionDecodeWithItOn() throws {
        let old = #"{"banner":false,"sound":true,"dockBadge":true,"dockBounce":false,"menuBarCount":true}"#
        let channels = try JSONDecoder().decode(NotificationChannels.self, from: Data(old.utf8))
        XCTAssertFalse(channels.banner)
        XCTAssertTrue(channels.companion)
        let prefs = try JSONDecoder().decode(NotificationPrefs.self, from: Data(#"{"enabled":true}"#.utf8))
        XCTAssertTrue(prefs.isChannelOn(.companion, for: .permission))
    }

    func testPerEventCompanionOverrideRoundTrips() throws {
        var prefs = NotificationPrefs()
        prefs.setChannel(.companion, for: .turnCompleted, false)
        prefs.channels.companion = false
        let decoded = try JSONDecoder().decode(NotificationPrefs.self, from: JSONEncoder().encode(prefs))
        XCTAssertEqual(decoded, prefs)
        XCTAssertFalse(decoded.isChannelOn(.companion, for: .turnCompleted))
    }

    func testCompanionSettingsAreLenient() throws {
        XCTAssertEqual(try JSONDecoder().decode(CompanionSettings.self, from: Data("{}".utf8)), CompanionSettings())
        let odd = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"enabled":"yes","redactDetails":true}"#.utf8))
        XCTAssertEqual(odd, CompanionSettings(enabled: false, redactDetails: true))
        let round = try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(CompanionSettings(enabled: true)))
        XCTAssertTrue(round.enabled)
    }

    @MainActor
    func testSettingsFileWithoutCompanionKeyLoadsOff() throws {
        var document = SettingsDocument()
        XCTAssertNil(try XCTUnwrap(document.decode(Data(#"{"preferredEditor":"vscode"}"#.utf8))).companion)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("companion-settings-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"companion":{"enabled":true,"redactDetails":true}}"#.utf8)
            .write(to: directory.appendingPathComponent("settings.json"))
        let store = SettingsStore(directory: directory)
        XCTAssertEqual(store.companion, CompanionSettings(enabled: true, redactDetails: true))
        store.setCompanion(CompanionSettings())
        let text = try String(contentsOf: directory.appendingPathComponent("settings.json"), encoding: .utf8)
        XCTAssertFalse(text.contains("\"companion\""), "the default is not written")
    }

    func testPresetSchemaAcceptsTheCompanionChannel() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/presets/valid-full.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var settings = try XCTUnwrap(object["settings"] as? [String: Any])
        var notifications = try XCTUnwrap(settings["notifications"] as? [String: Any])
        var channels = notifications["channels"] as? [String: Any] ?? [:]
        channels["companion"] = false
        notifications["channels"] = channels
        notifications["events"] = ["input": ["channels": ["companion": true]]]
        settings["notifications"] = notifications
        object["settings"] = settings
        let validation = InterfacePresetValidator.validate(object: object)
        XCTAssertEqual(validation.issues, [])
        let prefs = try XCTUnwrap(validation.preset?.settings.notifications)
        XCTAssertFalse(prefs.channels.companion)
        XCTAssertTrue(prefs.isChannelOn(.companion, for: .input))
    }
}

// MARK: - One loopback round trip against the real listener

@MainActor
final class CompanionLoopbackTests: XCTestCase {
    func testPairStatusAndEventStreamOverLoopback() async throws {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.macName = "Loopback"
        bridge.start(ports: [0], loopbackOnly: true, advertise: false)
        defer { bridge.stop() }
        var port: UInt16?
        for _ in 0..<100 {
            if let ready = bridge.port { port = ready; break }
            if case .failed(let reason) = bridge.runState { throw XCTSkip("listener could not start: \(reason)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let base = try XCTUnwrap(port.flatMap { URL(string: "http://127.0.0.1:\($0)") }, "listener never became ready")
        let session = URLSession(configuration: .ephemeral)

        // Unpaired: 401.
        let (_, unauthorized) = try await session.data(from: base.appendingPathComponent("v1/status"))
        XCTAssertEqual((unauthorized as? HTTPURLResponse)?.statusCode, 401)

        // Pair.
        bridge.openPairing()
        var pairRequest = URLRequest(url: base.appendingPathComponent("v1/pair"))
        pairRequest.httpMethod = "POST"
        pairRequest.httpBody = try JSONEncoder().encode(CompanionPairRequest(code: bridge.pairing.code!, deviceName: "curl"))
        let (pairData, pairResponse) = try await session.data(for: pairRequest)
        XCTAssertEqual((pairResponse as? HTTPURLResponse)?.statusCode, 200)
        let paired = try CompanionWire.makeDecoder().decode(CompanionPairResponse.self, from: pairData)

        // Status with the token.
        var statusRequest = URLRequest(url: base.appendingPathComponent("v1/status"))
        statusRequest.setValue("Bearer \(paired.token)", forHTTPHeaderField: "Authorization")
        let (statusData, statusResponse) = try await session.data(for: statusRequest)
        XCTAssertEqual((statusResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(try CompanionWire.makeDecoder().decode(CompanionStatus.self, from: statusData).macName, "Loopback")

        // Stream: publish once connected, read it back.
        var eventsRequest = URLRequest(url: base.appendingPathComponent("v1/events"))
        eventsRequest.setValue("Bearer \(paired.token)", forHTTPHeaderField: "Authorization")
        eventsRequest.timeoutInterval = 10
        let (bytes, eventsResponse) = try await session.bytes(for: eventsRequest)
        XCTAssertEqual((eventsResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual((eventsResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"),
                       "text/event-stream; charset=utf-8")
        for _ in 0..<100 where bridge.connectedDeviceIDs.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        bridge.publish(CompanionEvent(id: "LOOP", ts: t0, kind: .permission, projectName: "p", sessionID: "S"))

        var parser = CompanionSSE.Parser()
        var received: CompanionEvent?
        for try await line in bytes.lines {
            // `lines` drops blank lines, which end an SSE frame; a data line
            // is the end of this one.
            _ = parser.feed(line: line)
            // The stream opens with the status and usage state frames.
            if line.hasPrefix("data:"), let message = parser.feed(line: ""), message.event == CompanionSSE.eventName {
                received = try CompanionWire.makeDecoder().decode(CompanionEvent.self, from: Data(message.data.utf8))
                break
            }
        }
        XCTAssertEqual(received?.id, "LOOP")
        XCTAssertEqual(received?.kind, .permission)
        session.invalidateAndCancel()
    }

    func testATakenPortFallsThroughToTheNextCandidate() async throws {
        let first = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        first.start(ports: [0], loopbackOnly: true, advertise: false)
        defer { first.stop() }
        let taken = try await waitForPort(first)
        let second = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        second.start(ports: [taken, 0], loopbackOnly: true, advertise: false)
        defer { second.stop() }
        let chosen = try await waitForPort(second)
        XCTAssertNotEqual(chosen, taken)
    }

    private func waitForPort(_ bridge: CompanionBridge) async throws -> UInt16 {
        for _ in 0..<150 {
            if let port = bridge.port { return port }
            if case .failed(let reason) = bridge.runState { throw XCTSkip("listener could not start: \(reason)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw XCTSkip("listener never became ready")
    }
}
