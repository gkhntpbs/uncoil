import XCTest
@testable import Uncoil

/// 4.1 — the lifecycle is data on the descriptor, and choosers ask
/// `ProviderOffering` which providers to show.
final class ProviderLifecycleTests: XCTestCase {
    func testGeminiIsLegacyWithAntigravityAsItsSuccessor() {
        let lifecycle = AgentProvider.gemini.descriptor.lifecycle
        XCTAssertEqual(lifecycle.stage, .legacy)
        XCTAssertEqual(lifecycle.successor, .antigravity)
        XCTAssertEqual(lifecycle.migrationID, "gemini-to-antigravity.v1")
        XCTAssertEqual(lifecycle.effectiveDate, DateComponents(year: 2026, month: 6, day: 18))
        XCTAssertNotNil(lifecycle.stillWorksFor)
        XCTAssertEqual(AgentProvider.gemini.descriptor.lifecycleName, "Gemini CLI — API key only")
    }

    func testEveryOtherProviderIsCurrent() {
        for provider in AgentProvider.allCases where provider != .gemini {
            XCTAssertTrue(provider.descriptor.lifecycle.isCurrent, provider.rawValue)
        }
    }

    func testTheCompleteListsStayComplete() {
        XCTAssertTrue(AgentProvider.agents.contains(.gemini))
        XCTAssertTrue(AgentProvider.agents.contains(.antigravity))
        XCTAssertEqual(AgentProvider.sessionKinds, AgentProvider.allCases)
    }

    func testALegacyProviderIsHiddenWhenUnconfigured() {
        let detection = ProviderDetection(installed: [.claude, .gemini, .antigravity])
        let offered = ProviderOffering.offered(AgentProvider.agents, detection: detection)
        XCTAssertFalse(offered.contains(.gemini), "a binary on PATH alone is not configured")
        XCTAssertTrue(offered.contains(.antigravity))
        XCTAssertTrue(offered.contains(.claude))
    }

    func testALegacyProviderIsShownWhenReferenced() {
        let base = ProviderDetection(installed: [.gemini])
        for detection in [
            ProviderDetection(installed: base.installed, namedAccounts: [.gemini]),
            ProviderDetection(installed: base.installed, referencedBySessions: [.gemini]),
            ProviderDetection(installed: base.installed, referencedBySettings: [.gemini]),
            ProviderDetection(installed: base.installed, apiKeyAuthenticated: [.gemini]),
        ] {
            XCTAssertTrue(ProviderOffering.isOffered(.gemini, detection: detection))
        }
        XCTAssertFalse(
            ProviderOffering.isOffered(.gemini, detection: ProviderDetection(referencedBySessions: [.gemini])),
            "referenced but not installed: nothing to launch"
        )
    }

    /// A picker that holds Gemini keeps showing it, and existing sessions are
    /// not choosers: they launch exactly as before.
    func testNeverHiddenFromExistingSessions() throws {
        let offered = ProviderOffering.offered(
            AgentProvider.agents, detection: ProviderDetection(), keeping: .gemini
        )
        XCTAssertTrue(offered.contains(.gemini))
        let record = SessionRecord(projectID: UUID(), provider: .gemini, accountID: nil, title: "gemini: old")
        XCTAssertEqual(
            try XCTUnwrap(TerminalRegistry.launchCommand(for: record, resume: .fresh(nil), extraArguments: nil)),
            "gemini"
        )
    }

    func testTheUnconfiguredLauncherStripLeavesOutUnconfiguredLegacyProviders() {
        let detection = ProviderDetection(installed: [.claude, .gemini])
        let installed = Set([AgentProvider.claude, .gemini]).filter {
            ProviderOffering.isOffered($0, detection: detection)
        }
        XCTAssertTrue(LauncherPrefs.resolved(.default, installed: installed).contains(.claude))
        XCTAssertFalse(LauncherPrefs.resolved(.default, installed: installed).contains(.gemini))
    }
}

/// 4.10 — which notice, where, and when it stops.
final class ProviderNoticeTests: XCTestCase {
    private let configured = ProviderDetection(installed: [.gemini], referencedBySessions: [.gemini])

    func testNoNoticeWithoutGeminiConfigured() {
        XCTAssertTrue(ProviderNotice.notices(detection: ProviderDetection(), dismissals: .init()).isEmpty)
        XCTAssertTrue(ProviderNotice.notices(
            detection: ProviderDetection(installed: [.gemini]), dismissals: .init()
        ).isEmpty)
    }

    func testAGeminiUserGetsTheLegacyNoticeWithTheMigration() throws {
        let notice = try XCTUnwrap(ProviderNotice.notices(detection: configured, dismissals: .init()).first)
        XCTAssertEqual(notice.kind, .legacy)
        XCTAssertEqual(notice.provider, .gemini)
        XCTAssertEqual(notice.successor, .antigravity)
        XCTAssertTrue(notice.offersMigration)
        XCTAssertTrue(notice.message.contains("Antigravity CLI replaces it"))
    }

    func testAnAPIKeyUserGetsTheStillWorksVariantAndCanDismissForGood() throws {
        var detection = configured
        detection.apiKeyAuthenticated = [.gemini]
        let notice = try XCTUnwrap(ProviderNotice.notices(detection: detection, dismissals: .init()).first)
        XCTAssertEqual(notice.kind, .stillWorks)
        XCTAssertTrue(notice.message.contains("nothing is broken"))
        var dismissals = ProviderNoticeDismissals()
        dismissals.dismiss(notice)
        detection.installed.insert(.antigravity)
        XCTAssertTrue(
            ProviderNotice.notices(detection: detection, dismissals: dismissals).isEmpty,
            "permanent: not even the successor's arrival brings it back"
        )
        XCTAssertTrue(ProviderNotice.pendingMigrations(detection: detection).isEmpty)
    }

    func testDismissalSticksPerMigrationID() throws {
        let notice = try XCTUnwrap(ProviderNotice.notices(detection: configured, dismissals: .init()).first)
        var dismissals = ProviderNoticeDismissals()
        dismissals.dismiss(notice)
        XCTAssertTrue(ProviderNotice.notices(detection: configured, dismissals: dismissals).isEmpty)
        XCTAssertNotNil(dismissals.record(for: "gemini-to-antigravity.v1"))
        XCTAssertNil(dismissals.record(for: "gemini-to-antigravity.v2"), "a new migration id is a new question")
        let data = try JSONEncoder().encode(dismissals)
        XCTAssertEqual(try JSONDecoder().decode(ProviderNoticeDismissals.self, from: data), dismissals)
    }

    func testItIsOfferedOnceMoreWhenTheSuccessorIsInstalled() throws {
        let notice = try XCTUnwrap(ProviderNotice.notices(detection: configured, dismissals: .init()).first)
        var dismissals = ProviderNoticeDismissals()
        dismissals.dismiss(notice)
        var installed = configured
        installed.installed.insert(.antigravity)
        let again = try XCTUnwrap(ProviderNotice.notices(detection: installed, dismissals: dismissals).first)
        XCTAssertEqual(again.kind, .successorInstalled)
        XCTAssertTrue(again.message.contains("migrate Uncoil's setup?"))
        dismissals.dismiss(again)
        XCTAssertTrue(ProviderNotice.notices(detection: installed, dismissals: dismissals).isEmpty, "only once")
    }

    func testAnAppliedMigrationEndsTheConversation() {
        var detection = configured
        detection.appliedMigrations = ["gemini-to-antigravity.v1"]
        XCTAssertTrue(ProviderNotice.notices(detection: detection, dismissals: .init()).isEmpty)
        XCTAssertTrue(ProviderNotice.pendingMigrations(detection: detection).isEmpty)
    }

    func testAPendingMigrationBadgesTheAgentsPaneEvenWhenTheBannerIsDismissed() throws {
        XCTAssertEqual(ProviderNotice.pendingMigrations(detection: configured), [.gemini])
        XCTAssertEqual(
            SettingsAttention.pane(for: [], usageTrustRequired: false, pendingMigrations: [.gemini]),
            SettingsView.Pane.agent(.gemini).id
        )
        XCTAssertEqual(
            SettingsAttention.pane(for: [.claude], usageTrustRequired: false, pendingMigrations: [.gemini]),
            SettingsView.Pane.agents.id
        )
        XCTAssertEqual(
            SettingsAttention.badgeCount(pendingUpdates: [.claude], usageTrustRequired: true, pendingMigrations: [.gemini]),
            3
        )
        XCTAssertNil(SettingsAttention.pane(for: [], usageTrustRequired: false, pendingMigrations: []))
    }
}

/// Onboarding offers Antigravity to new users and Gemini only where detected,
/// without a new step and without re-running for existing users.
@MainActor
final class ProviderOnboardingTests: XCTestCase {
    func testNewUsersAreOfferedAntigravityNotGemini() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lifecycle-onboarding-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(directory: root)
        XCTAssertTrue(settings.offeredAgents.contains(.antigravity))
        XCTAssertFalse(settings.offeredAgents.contains(.gemini))

        settings.providersInSessions = [.gemini]
        XCTAssertFalse(settings.offeredAgents.contains(.gemini), "still not installed")
        XCTAssertFalse(OnboardingStep.allCases.map(\.rawValue).contains("migration"), "no new step")
        XCTAssertEqual(OnboardingFlow.currentVersion, 3, "existing users get the banner, not a re-run")
    }
}
