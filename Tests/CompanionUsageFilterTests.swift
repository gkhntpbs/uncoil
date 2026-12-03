import AppKit
import SwiftUI
import XCTest
@testable import Uncoil

// Which accounts' usage the Mac sends to paired devices: the setting, the list
// of accounts it is chosen from, and the filter on both ways a report leaves
// the Mac — `GET /v1/usage` and the `usage` event.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func snapshot(_ provider: AgentProvider, account: UUID?, session: Double = 30) -> UsageSnapshot {
    UsageSnapshot(
        provider: provider,
        accountID: account,
        primaryWindow: UsageWindow(id: "\(provider.rawValue).five_hour", title: "Session limit", usedPercent: session,
                                   resetsAt: t0.addingTimeInterval(3600), windowMinutes: 300),
        source: .claudeOAuthAPI,
        updatedAt: t0
    )
}

final class CompanionUsageFilterSettingsTests: XCTestCase {
    func testNewAccountsAreSentUntilHidden() {
        var settings = CompanionSettings()
        XCTAssertEqual(settings.hiddenUsageAccounts, [])
        XCTAssertTrue(settings.sendsUsage(of: "claude.default"), "an account never seen before is sent")
        XCTAssertTrue(settings.sendsUsage(of: "codex.\(UUID().uuidString)"))

        settings.setSendsUsage(of: "codex.default", false)
        settings.setSendsUsage(of: "claude.default", false)
        settings.setSendsUsage(of: "claude.default", false)
        XCTAssertEqual(settings.hiddenUsageAccounts, ["claude.default", "codex.default"], "unique and sorted")
        XCTAssertFalse(settings.sendsUsage(of: "claude.default"))

        settings.setSendsUsage(of: "claude.default", true)
        XCTAssertEqual(settings.hiddenUsageAccounts, ["codex.default"])
    }

    func testTheChoicePersistsAndOldFilesDecode() throws {
        var settings = CompanionSettings(enabled: true)
        settings.setSendsUsage(of: "claude.default", false)
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(CompanionSettings.self, from: data), settings)

        let old = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"enabled":true}"#.utf8))
        XCTAssertEqual(old.hiddenUsageAccounts, [], "a file from before the setting sends everything")
        let odd = try JSONDecoder().decode(
            CompanionSettings.self, from: Data(#"{"enabled":true,"hiddenUsageAccounts":"claude.default"}"#.utf8))
        XCTAssertEqual(odd.hiddenUsageAccounts, [], "a mistyped value falls back rather than failing the file")
        XCTAssertTrue(odd.enabled)
    }

    @MainActor
    func testTheChoiceSurvivesARestartOfTheSettingsStore() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("uncoil-usage-filter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = SettingsStore(directory: directory)
        var next = store.companion
        next.setSendsUsage(of: "claude.default", false)
        store.setCompanion(next)

        let reopened = SettingsStore(directory: directory)
        XCTAssertEqual(reopened.companion.hiddenUsageAccounts, ["claude.default"])
        XCTAssertFalse(reopened.companion.sendsUsage(of: "claude.default"))
        XCTAssertTrue(reopened.companion.sendsUsage(of: "codex.default"))
    }
}

final class CompanionUsageAccountOptionTests: XCTestCase {
    func testEveryKnownAccountIsListedInReportOrder() {
        let work = AccountProfile(provider: .claude, name: "Work", directoryName: "work")
        let personal = AccountProfile(provider: .codex, name: "Personal", directoryName: nil)
        let options = CompanionUsageAccountOption.all(
            installed: [.codex, .claude],
            accounts: [personal, work],
            reported: []
        )
        XCTAssertEqual(options.map(\.id), [
            "claude.default",
            "claude.\(work.id.uuidString)",
            // Codex's default login is the "Personal" account, so no separate row.
            "codex.\(personal.id.uuidString)",
        ])
        XCTAssertEqual(options.map(\.title), ["Claude · Default", "Claude · Work", "Codex · Personal"])
    }

    func testAReadingOfTheDefaultLandsOnItsAccountAndStrayReadingsAreListed() {
        let personal = AccountProfile(provider: .claude, name: "Personal", directoryName: nil)
        let gone = UUID()
        let reported = [UsageKey(provider: .claude, accountID: nil), UsageKey(provider: .claude, accountID: gone)]
            .map { CompanionUsageMapper.canonical($0, accounts: [personal]) }
        let options = CompanionUsageAccountOption.all(installed: [], accounts: [personal], reported: reported)
        XCTAssertEqual(options.map(\.id), ["claude.\(personal.id.uuidString)", "claude.\(gone.uuidString)"])
        XCTAssertEqual(options.map(\.title), ["Claude · Personal", "Claude · Removed account"])
        XCTAssertEqual(CompanionUsageAccountOption.all(installed: [.codex], accounts: [], reported: []).map(\.title),
                       ["Codex"], "a provider with only its default login is named alone")
    }

    func testIdsMatchTheReport() {
        let id = UUID()
        let report = CompanionUsageMapper.report(
            entries: [UsageKey(provider: .claude, accountID: id): UsageEntry(snapshot: snapshot(.claude, account: id))],
            accountName: { _ in nil }, redact: false, now: t0
        )
        XCTAssertEqual(report.accounts.map(\.id), [CompanionUsageMapper.accountID(UsageKey(provider: .claude, accountID: id))])
    }
}

@MainActor
private final class RecordingStream: CompanionStreamClient {
    var written = ""
    func write(_ data: Data) { written += String(decoding: data, as: UTF8.self) }
    func close() {}
}

@MainActor
final class CompanionUsageFilterBridgeTests: XCTestCase {
    private var now = t0
    private let work = UUID()
    private var hidden: Set<String> = []

    private func makeBridge() -> CompanionBridge {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.macName = "Test Mac"
        bridge.clock = { [unowned self] in now }
        bridge.usageReport = { [unowned self] redact in
            CompanionUsageMapper.report(
                entries: [
                    UsageKey(provider: .claude, accountID: nil): UsageEntry(snapshot: snapshot(.claude, account: nil)),
                    UsageKey(provider: .claude, accountID: work): UsageEntry(snapshot: snapshot(.claude, account: work, session: 70)),
                    UsageKey(provider: .codex, accountID: nil): UsageEntry(snapshot: snapshot(.codex, account: nil)),
                ],
                accountName: { _ in nil }, redact: redact, now: now
            )
        }
        bridge.hiddenUsageAccounts = { [unowned self] in hidden }
        return bridge
    }

    private var workID: String { "claude.\(work.uuidString)" }

    private func usage(_ bridge: CompanionBridge, token: String) throws -> CompanionUsageReport {
        let request = CompanionHTTPRequest(method: "GET", path: "/v1/usage",
                                           headers: ["authorization": "Bearer \(token)"], body: Data())
        guard case .respond(let response) = bridge.route(request, remote: "a") else { throw XCTSkip("no response") }
        XCTAssertEqual(response.status, 200)
        return try CompanionWire.makeDecoder().decode(CompanionUsageReport.self, from: response.body)
    }

    func testAHiddenAccountIsLeftOutOfTheRoute() throws {
        let bridge = makeBridge()
        let (_, token) = try XCTUnwrap(bridge.devices.register(name: "Wrist", kind: .watch, now: t0))
        XCTAssertEqual(Set(try usage(bridge, token: token).accounts.map(\.id)), ["claude.default", workID, "codex.default"])

        hidden = [workID, "codex.default"]
        let filtered = try usage(bridge, token: token)
        XCTAssertEqual(filtered.accounts.map(\.id), ["claude.default"])
        XCTAssertFalse(String(decoding: try CompanionWire.makeEncoder().encode(filtered), as: UTF8.self).contains(work.uuidString),
                       "nothing of a hidden account leaves the Mac")
    }

    func testAHiddenAccountIsLeftOutOfTheEventAndTheChangeGoesOutAtOnce() throws {
        let bridge = makeBridge()
        let watch = RecordingStream()
        bridge.attach(watch, deviceID: UUID(), lastEventID: nil, kind: CompanionWire.clientWatch)
        bridge.usageChanged()
        XCTAssertTrue(watch.written.contains(workID))
        let sent = watch.written

        // Within the throttle's interval: an ordinary change would wait.
        hidden = [workID]
        now = t0.addingTimeInterval(2)
        bridge.usageFilterChanged()
        let next = String(watch.written.dropFirst(sent.count))
        XCTAssertTrue(next.hasPrefix("event: usage\ndata: {"), "hiding an account is sent without waiting")
        XCTAssertFalse(next.contains(workID))
        XCTAssertFalse(next.contains(work.uuidString))
        XCTAssertTrue(next.contains("claude.default"))

        // And it stays hidden in every later report.
        hidden = [workID]
        now = t0.addingTimeInterval(CompanionBridge.usagePushInterval + 5)
        bridge.usageFilterChanged()
        XCTAssertFalse(String(watch.written.dropFirst(sent.count)).contains(work.uuidString))
        bridge.stop()
    }

    func testHidingEverythingSendsAnEmptyReport() throws {
        let bridge = makeBridge()
        let (_, token) = try XCTUnwrap(bridge.devices.register(name: "Wrist", kind: .watch, now: t0))
        hidden = ["claude.default", workID, "codex.default"]
        XCTAssertEqual(try usage(bridge, token: token).accounts, [])
    }
}

/// The section on Settings › Watch & iPhone, drawn offscreen inside a settings
/// form at the window's width, to look for clipped rows.
///
/// Set `TEST_RUNNER_UNCOIL_COMPANION_SAMPLE_DIR` to a folder to write the PNGs.
@MainActor
final class CompanionUsageAccountsSectionRenderTests: XCTestCase {
    private func render(_ options: [CompanionUsageAccountOption], hidden: Set<String>, width: CGFloat, name: String) throws -> NSBitmapImageRep {
        let view = SettingsPage(title: "Watch & iPhone") {
            CompanionUsageAccountsSection(options: options, isSent: { !hidden.contains($0) }, setSent: { _, _ in })
        }
        .frame(width: width, height: 420)
        .background(Theme.bg)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 420)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let directory = ProcessInfo.processInfo.environment["UNCOIL_COMPANION_SAMPLE_DIR"] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("settings-usage-\(name).png"))
        }
        return rep
    }

    func testTheSectionRenders() throws {
        let work = AccountProfile(provider: .claude, name: "Work — the long-named studio account for client projects",
                                  directoryName: "work")
        let personal = AccountProfile(provider: .codex, name: "Personal", directoryName: nil)
        let options = CompanionUsageAccountOption.all(installed: [.claude, .codex, .gemini], accounts: [work, personal], reported: [])
        XCTAssertEqual(options.count, 4)
        let rep = try render(options, hidden: ["claude.\(work.id.uuidString)"], width: 640, name: "accounts")
        XCTAssertGreaterThan(rep.pixelsWide, 0)
        _ = try render([], hidden: [], width: 640, name: "empty")
        _ = try render(options, hidden: [], width: 460, name: "narrow")
    }
}
