import XCTest
@testable import Uncoil

/// The Settings gear's badge leads to its own source.
@MainActor
final class SettingsAttentionTests: XCTestCase {
    func testNothingPendingKeepsTheLastPage() {
        XCTAssertNil(SettingsAttention.pane(for: []))
    }

    func testOneUpdateOpensThatAgentsPage() {
        let pane = SettingsAttention.pane(for: [.codex])
        XCTAssertEqual(pane, "agent.codex")
        XCTAssertEqual(pane.flatMap(SettingsView.Pane.resolve), .agent(.codex))
    }

    func testSeveralUpdatesOpenTheAgentList() {
        XCTAssertEqual(SettingsAttention.pane(for: [.claude, .codex]), "agents")
    }

    /// The usage reading's one-time folder approval badges the gear and leads
    /// to General, where the troubleshooting list and its Fix live — unless
    /// an update is also waiting, which keeps the click.
    func testTrustRequiredBadgesUsagePane() {
        XCTAssertEqual(SettingsAttention.pane(for: [], usageTrustRequired: true), "general")
        XCTAssertEqual(
            SettingsAttention.pane(for: [], usageTrustRequired: true).flatMap(SettingsView.Pane.resolve),
            .general
        )
        XCTAssertNil(SettingsAttention.pane(for: [], usageTrustRequired: false))
        XCTAssertEqual(SettingsAttention.pane(for: [.codex], usageTrustRequired: true), "agent.codex")
        XCTAssertEqual(SettingsAttention.badgeCount(pendingUpdates: [], usageTrustRequired: true), 1)
        XCTAssertEqual(SettingsAttention.badgeCount(pendingUpdates: [.codex], usageTrustRequired: true), 2)
        XCTAssertEqual(SettingsAttention.badgeCount(pendingUpdates: [], usageTrustRequired: false), 0)
    }
}
