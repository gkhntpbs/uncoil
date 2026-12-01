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
/// - `events`: send a burst of fixture events (every kind, long names);
/// - `usage`: change the fixture usage figures and push them;
/// - `offline` / `online`: stop and restart the listener, to show the watch
///   losing and finding the Mac;
/// - `stop`: end the run.
///
/// With `TEST_RUNNER_UNCOIL_SIM_HARNESS_FIXTURE=1` the bridge also answers
/// `/v1/status` and `/v1/usage` with fixture data: sessions in every
/// attention state and accounts at 0%, 100%, stale, unavailable and with long
/// names — what the watch screenshots are taken against.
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
        let fixture = env["UNCOIL_SIM_HARNESS_FIXTURE"] == "1"
        var usageStep = 0
        if fixture {
            let ids = (0..<7).map { _ in UUID().uuidString }
            bridge.attentionSnapshot = { _ in
                [
                    CompanionAttentionItem(sessionID: ids[0], kind: .permission, projectName: "uncoil", sessionTitle: "Release notes"),
                    CompanionAttentionItem(sessionID: ids[1], kind: .permission, projectName: "landing", sessionTitle: "Deploy"),
                    CompanionAttentionItem(sessionID: ids[2], kind: .input, projectName: "uncoil", sessionTitle: "Watch"),
                    CompanionAttentionItem(sessionID: ids[3], kind: .input, projectName: "api", sessionTitle: "Auth"),
                    CompanionAttentionItem(sessionID: ids[4], kind: .input, projectName: "api", sessionTitle: "Tests"),
                    CompanionAttentionItem(sessionID: ids[5], kind: .input, projectName: "docs", sessionTitle: "Guide"),
                    CompanionAttentionItem(sessionID: ids[6], kind: .backgroundWait, projectName: "uncoil", sessionTitle: "Build"),
                ]
            }
            bridge.unseenDoneSessions = { [ids[4], ids[5]] }
            bridge.usageReport = { redact in Self.fixtureUsage(step: usageStep, redact: redact) }
        }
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
            if take("events") {
                for event in Self.fixtureEvents() { bridge.publish(event) }
                write("PUBLISHED fixture events")
            }
            if take("usage") {
                usageStep += 1
                bridge.usageChanged()
                write("USAGE step=\(usageStep)")
            }
            if take("offline") {
                bridge.stop()
                write("OFFLINE")
            }
            if take("online") {
                bridge.start(advertise: false)
                write("ONLINE")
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

    /// Accounts in every state the watch has to draw.
    static func fixtureUsage(step: Int, redact: Bool) -> CompanionUsageReport {
        let now = Date()
        func window(_ kind: CompanionUsageWindowKind, _ title: String, used: Double, resetIn: TimeInterval?) -> CompanionUsageWindow {
            CompanionUsageWindow(kind: kind, title: title, usedPercent: used, resetsAt: resetIn.map { now.addingTimeInterval($0) })
        }
        let shift = Double(step * 7)
        return CompanionUsageReport(generatedAt: now, accounts: [
            CompanionUsageAccount(
                id: "claude.a", provider: "claude", providerName: "Claude", accountName: redact ? nil : "Personal", plan: redact ? nil : "Max",
                windows: [window(.session, "Session limit", used: min(100, 18 + shift), resetIn: 2 * 3600 + 14 * 60),
                          window(.weekly, "Weekly limit", used: 46, resetIn: 3 * 86_400),
                          window(.other, "Weekly limit · Opus", used: 71, resetIn: 3 * 86_400)],
                updatedAt: now.addingTimeInterval(-90)),
            CompanionUsageAccount(
                id: "claude.b", provider: "claude", providerName: "Claude",
                accountName: redact ? nil : "Work — Platform Engineering Team", plan: redact ? nil : "Team",
                windows: [window(.session, "Session limit", used: 100, resetIn: 38 * 60),
                          window(.weekly, "Weekly limit", used: 88, resetIn: 26 * 3600)],
                limitReached: true, updatedAt: now.addingTimeInterval(-60)),
            CompanionUsageAccount(
                id: "codex.a", provider: "codex", providerName: "Codex", accountName: redact ? nil : "Default",
                windows: [window(.session, "5h limit", used: 0, resetIn: 5 * 3600),
                          window(.weekly, "Weekly limit", used: 0, resetIn: 6 * 86_400)],
                updatedAt: now.addingTimeInterval(-30)),
            CompanionUsageAccount(
                id: "codex.b", provider: "codex", providerName: "Codex", accountName: redact ? nil : "Side project",
                windows: [window(.session, "5h limit", used: 62, resetIn: 50 * 60),
                          window(.weekly, "Weekly limit", used: 91, resetIn: 2 * 86_400)],
                stale: true, updatedAt: now.addingTimeInterval(-18 * 60)),
            CompanionUsageAccount(
                id: "antigravity.default", provider: "antigravity", providerName: "Antigravity",
                windows: [CompanionUsageWindow(kind: .session, title: "Gemini 3 Pro quota", usedPercent: 35, resetNote: "Resets 3:00pm")],
                updatedAt: now.addingTimeInterval(-4 * 60), bestEffort: true),
            CompanionUsageAccount(
                id: "gemini.default", provider: "gemini", providerName: "Gemini", windows: [],
                updatedAt: now.addingTimeInterval(-10 * 60), unavailable: .notReported),
        ])
    }

    /// Every event kind, with names long enough to wrap.
    static func fixtureEvents() -> [CompanionEvent] {
        let now = Date()
        let samples: [(CompanionEventKind, String?, String?, TimeInterval)] = [
            (.problem, "uncoil", "Nightly build", -40 * 60),
            (.backgroundWait, "api", "Integration tests", -31 * 60),
            (.turnDone, "docs", "Guide", -22 * 60),
            (.input, "platform-infrastructure-monorepo", "Migrate the deployment pipeline to the new runners", -15 * 60),
            (.turnDone, "api", "Tests", -9 * 60),
            (.test, nil, nil, -6 * 60),
            (.input, "uncoil", "Watch", -4 * 60),
            (.permission, "landing", "Deploy", -2 * 60),
            (.permission, "uncoil", "Release notes for the next edge build", -30),
        ]
        return samples.map { kind, project, title, offset in
            CompanionEvent(ts: now.addingTimeInterval(offset), kind: kind, projectName: project, sessionTitle: title,
                           sessionID: kind == .test ? nil : UUID().uuidString)
        }
    }
}
