import XCTest
@testable import Uncoil

// Measuring the watch link: the per-device traffic window the Mac logs, and
// the signed log upload a watch sends on the user's tap.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

/// A signed request as a device would send it.
func companionSignedRequest(_ method: String, _ path: String, deviceID: UUID, token: String,
                            body: Data = Data(), headers extra: [String: String] = [:], now: Date) -> CompanionHTTPRequest {
    var headers: [String: String] = [:]
    for (name, value) in CompanionSigning.headers(credential: CompanionCredential(deviceID: deviceID.uuidString, token: token),
                                                  method: method, path: path, body: body, now: now) {
        headers[name.lowercased()] = value
    }
    for (name, value) in extra { headers[name.lowercased()] = value }
    return CompanionHTTPRequest(method: method, path: path, headers: headers, body: body)
}

final class CompanionTrafficWindowTests: XCTestCase {
    func testCountsUntilTheWindowEndsThenReportsItOnce() {
        var window = CompanionTrafficWindow(length: 300)
        XCTAssertNil(window.record(.request, at: t0))
        XCTAssertNil(window.record(.stream, at: t0.addingTimeInterval(10)))
        XCTAssertNil(window.record(.close, at: t0.addingTimeInterval(50)))
        XCTAssertNil(window.record(.poll, at: t0.addingTimeInterval(299)))
        let summary = window.record(.request, at: t0.addingTimeInterval(300))
        XCTAssertEqual(summary, CompanionTrafficWindow.Summary(requests: 2, streams: 1, closes: 1, polls: 1, minutes: 5))
        XCTAssertEqual(summary?.text, "2 requests, 1 streams, 1 closes, 1 polls in 5 min")
        // The request that rolled the window over is the new window's first.
        XCTAssertEqual(window.current.requests, 1)
        XCTAssertNil(window.record(.request, at: t0.addingTimeInterval(310)), "reported once, not on every request")
    }

    func testAClockGoingBackStartsAFreshWindow() {
        var window = CompanionTrafficWindow(length: 300)
        _ = window.record(.request, at: t0)
        XCTAssertNotNil(window.record(.request, at: t0.addingTimeInterval(-5)))
    }
}

@MainActor
final class CompanionDiagnosticsRouteTests: XCTestCase {
    private var now = t0
    private var written: [(String, String)] = []
    private var logged: [String] = []

    private func makeBridge() -> CompanionBridge {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.clock = { [unowned self] in now }
        bridge.writeDiagnostics = { [unowned self] in written.append(($0, $1)) }
        bridge.log = { [unowned self] in logged.append($0) }
        return bridge
    }

    private func respond(_ bridge: CompanionBridge, _ request: CompanionHTTPRequest) -> CompanionHTTPResponse {
        if case .respond(let response) = bridge.route(request, remote: "10.0.0.5") { return response }
        return CompanionHTTPResponse(status: 200)
    }

    private func upload(_ text: String) -> Data {
        try! JSONEncoder().encode(CompanionDiagnosticsUpload(text: text))
    }

    func testASignedUploadIsWrittenAndAdvertised() throws {
        let bridge = makeBridge()
        let (device, token) = try XCTUnwrap(bridge.devices.register(name: "Wrist", kind: .watch, now: t0))
        XCTAssertTrue(bridge.capabilities.contains(CompanionWire.capabilityDiagnostics))
        let body = upload("line one\nline\u{07} two")
        let answer = respond(bridge, companionSignedRequest("POST", CompanionWire.diagnosticsPath, deviceID: device.id,
                                                            token: token, body: body, now: now))
        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(written.count, 1)
        XCTAssertTrue(written[0].0.hasPrefix("Wrist"))
        XCTAssertEqual(written[0].1, "line one\nline two", "control characters never reach the file")
    }

    func testUnsignedOversizedAndTooFrequentUploadsAreRefused() throws {
        let bridge = makeBridge()
        let (device, token) = try XCTUnwrap(bridge.devices.register(name: "Wrist", kind: .watch, now: t0))
        let unsigned = CompanionHTTPRequest(method: "POST", path: CompanionWire.diagnosticsPath, headers: [:], body: upload("x"))
        XCTAssertEqual(respond(bridge, unsigned).status, 401)
        let big = upload(String(repeating: "a", count: CompanionBridge.diagnosticsMaxBytes + 1))
        XCTAssertEqual(respond(bridge, companionSignedRequest("POST", CompanionWire.diagnosticsPath, deviceID: device.id,
                                                              token: token, body: big, now: now)).status, 413)
        for _ in 0..<(CompanionBridge.diagnosticsLimit - 1) {
            XCTAssertEqual(respond(bridge, companionSignedRequest("POST", CompanionWire.diagnosticsPath, deviceID: device.id,
                                                                  token: token, body: upload("ok"), now: now)).status, 200)
        }
        XCTAssertEqual(respond(bridge, companionSignedRequest("POST", CompanionWire.diagnosticsPath, deviceID: device.id,
                                                              token: token, body: upload("ok"), now: now)).status, 429)
        XCTAssertEqual(written.count, CompanionBridge.diagnosticsLimit - 1)
    }

    func testWithoutAWriterTheRouteIsNotOffered() throws {
        let bridge = makeBridge()
        bridge.writeDiagnostics = nil
        XCTAssertFalse(bridge.capabilities.contains(CompanionWire.capabilityDiagnostics))
        let (device, token) = try XCTUnwrap(bridge.devices.register(name: "Wrist", kind: .watch, now: t0))
        XCTAssertEqual(respond(bridge, companionSignedRequest("POST", CompanionWire.diagnosticsPath, deviceID: device.id,
                                                              token: token, body: upload("x"), now: now)).status, 404)
    }

    func testTheMacLogsOneTrafficLinePerDevicePerWindow() throws {
        let bridge = makeBridge()
        let (device, token) = try XCTUnwrap(bridge.devices.register(name: "Wrist", kind: .watch, now: t0))
        for second in stride(from: 0, to: 300, by: 30) {
            now = t0.addingTimeInterval(TimeInterval(second))
            _ = respond(bridge, companionSignedRequest("GET", CompanionWire.statusPath, deviceID: device.id, token: token, now: now))
        }
        XCTAssertFalse(logged.contains { $0.hasPrefix("traffic:") })
        now = t0.addingTimeInterval(301)
        _ = respond(bridge, companionSignedRequest("GET", CompanionWire.statusPath, deviceID: device.id, token: token, now: now))
        let lines = logged.filter { $0.hasPrefix("traffic:") }
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains("10 requests"), lines[0])
    }
}
