import XCTest
@testable import Uncoil

/// A real bridge on the local network for driving the watch app in the
/// simulator — not a test of its own, and skipped unless asked for.
///
/// Set `TEST_RUNNER_UNCOIL_SIM_HARNESS_DIR` to a folder (under `.build-cache/`)
/// and run only this test. The bridge listens on 7860–7869 on every interface,
/// with an in-memory device list (nothing of the user's real data is read or
/// written), and is driven through files in that folder:
///
/// - `approve` / `deny`: answer the oldest waiting pairing request;
/// - `publish`: send a test event;
/// - `stop`: end the run.
///
/// Everything it sees goes to `harness.log` in the same folder.
/// `TEST_RUNNER_UNCOIL_SIM_HARNESS_SECONDS` bounds the run (default 600).
@MainActor
final class CompanionSimulatorHarnessTests: XCTestCase {
    func testRunBridgeForTheWatchSimulator() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["UNCOIL_SIM_HARNESS_DIR"] else { throw XCTSkip("harness not requested") }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let logURL = dir.appendingPathComponent("harness.log")
        try? FileManager.default.removeItem(at: logURL)
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        func write(_ line: String) {
            let stamp = ISO8601DateFormatter().string(from: Date())
            log.write(Data("\(stamp) \(line)\n".utf8))
        }

        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.macName = "Uncoil Sim Harness"
        bridge.onPairRequest = { write("REQUEST name=\($0.deviceName) code=\($0.confirmationCode) from=\($0.remote)") }
        bridge.onPairRequestResolved = { write("RESOLVED \($0.uuidString)") }
        bridge.start(advertise: false)
        defer { bridge.stop() }
        for _ in 0..<250 where bridge.port == nil {
            if case .failed(let reason) = bridge.runState { throw XCTSkip("could not start: \(reason)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let port = try XCTUnwrap(bridge.port)
        write("LISTENING port=\(port) addresses=\(CompanionIdentityStore.localIPv4Addresses()) macID=\(bridge.macID)")

        let seconds = Double(env["UNCOIL_SIM_HARNESS_SECONDS"] ?? "") ?? 600
        let deadline = Date().addingTimeInterval(seconds)
        var lastConnected: [UUID: Int] = [:]
        var lastHeadline = ""
        func take(_ name: String) -> Bool {
            let url = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { return false }
            try? FileManager.default.removeItem(at: url)
            return true
        }
        while Date() < deadline {
            if take("stop") { break }
            if take("approve"), let first = bridge.pendingPairRequests().first {
                write("APPROVE \(first.deviceName) code=\(first.confirmationCode) ok=\(bridge.approvePairRequest(first.handle))")
            }
            if take("deny"), let first = bridge.pendingPairRequests().first {
                write("DENY \(first.deviceName) ok=\(bridge.denyPairRequest(first.handle))")
            }
            if take("publish") {
                bridge.publishTest()
                write("PUBLISHED test event")
            }
            if bridge.connectedDeviceIDs != lastConnected {
                lastConnected = bridge.connectedDeviceIDs
                write("STREAMS \(bridge.devices.devices.map { "\($0.name)[\($0.kind.rawValue)]=\(lastConnected[$0.id] ?? 0)" })")
            }
            if let summary = bridge.connectionSummary(enabled: true), summary.headline != lastHeadline {
                lastHeadline = summary.headline
                write("SUMMARY health=\(summary.health.rawValue) headline=\(summary.headline)")
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        write("DONE")
    }
}
