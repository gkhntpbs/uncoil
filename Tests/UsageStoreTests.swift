import XCTest
@testable import Uncoil

/// A provider whose strategies the test supplies.
private struct StubProvider: UsageProvider {
    var provider: AgentProvider
    var make: () -> [UsageFetchStrategy]
    /// Records what the store asked for, so the promise that a timed refresh
    /// never gets permission to raise a dialog can be asserted rather than
    /// assumed.
    var permissions: PermissionLog = .init()

    final class PermissionLog: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool] = []

        func record(_ userInitiated: Bool) {
            lock.lock(); values.append(userInitiated); lock.unlock()
        }

        var asked: [Bool] {
            lock.lock(); defer { lock.unlock() }
            return values
        }
    }

    func strategies(
        for account: UsageAccountContext, userInitiated: Bool
    ) -> [UsageFetchStrategy] {
        permissions.record(userInitiated)
        return make()
    }
}

private struct ScriptedStrategy: UsageFetchStrategy {
    var source: UsageSource
    var available: Bool = true
    var script: Script

    /// Answers change between calls, which is how a refresh that succeeds and
    /// then fails is expressed.
    final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var results: [Result<UsageSnapshot, UsageFetchError>]
        private(set) var callCount = 0

        init(_ results: [Result<UsageSnapshot, UsageFetchError>]) {
            self.results = results
        }

        func next() throws -> UsageSnapshot {
            lock.lock()
            callCount += 1
            let result = results.isEmpty ? nil : results.removeFirst()
            lock.unlock()
            guard let result else { throw UsageFetchError(.notApplicable) }
            return try result.get()
        }

        var calls: Int {
            lock.lock(); defer { lock.unlock() }
            return callCount
        }
    }

    func isAvailable() -> Bool { available }
    func fetch() async throws -> UsageSnapshot { try script.next() }
}

private func snapshot(used: Double, at time: TimeInterval) -> UsageSnapshot {
    UsageSnapshot(
        provider: .codex,
        primaryWindow: UsageWindow(id: "p", title: "Session", usedPercent: used),
        source: .codexOAuthAPI,
        updatedAt: Date(timeIntervalSince1970: time)
    )
}

@MainActor
final class UsageStoreTests: XCTestCase {
    private let key = UsageKey(provider: .codex, accountID: nil)
    private var currentTime = Date(timeIntervalSince1970: 1_700_000_000)

    private func store(_ script: ScriptedStrategy.Script, available: Bool = true) -> UsageStore {
        UsageStore(
            providers: [StubProvider(provider: .codex) {
                [ScriptedStrategy(source: .codexOAuthAPI, available: available, script: script)]
            }],
            clock: { [weak self] in self?.currentTime ?? Date(timeIntervalSince1970: 0) }
        )
    }

    // MARK: - The ordinary path

    func testASuccessfulRefreshIsCached() async {
        let script = ScriptedStrategy.Script([.success(snapshot(used: 20, at: 1_700_000_000))])
        let store = store(script)

        let entry = await store.refresh(key: key, account: .providerDefault, userInitiated: true)

        XCTAssertEqual(entry.snapshot?.primaryWindow?.usedPercent, 20)
        XCTAssertFalse(entry.isStale)
        XCTAssertEqual(entry.lastSuccessfulRefresh, currentTime)
        XCTAssertEqual(store.snapshot(for: key)?.primaryWindow?.usedPercent, 20)
    }

    // MARK: - Stale preservation

    /// The rule the display depends on: a failed refresh never blanks a good
    /// snapshot. Replacing real numbers with nothing makes the figure flicker
    /// on every transient failure, and an absence is indistinguishable from a
    /// limit that has genuinely gone away.
    func testAFailedRefreshKeepsTheOldNumbersAndMarksThemStale() async {
        let script = ScriptedStrategy.Script([
            .success(snapshot(used: 20, at: 1_700_000_000)),
            .failure(UsageFetchError(.timedOut)),
        ])
        let store = store(script)

        await store.refresh(key: key, account: .providerDefault, userInitiated: true)
        currentTime = currentTime.addingTimeInterval(600)
        let entry = await store.refresh(key: key, account: .providerDefault, userInitiated: true)

        XCTAssertEqual(entry.snapshot?.primaryWindow?.usedPercent, 20)
        XCTAssertTrue(entry.isStale)
        XCTAssertEqual(entry.error, "timedOut")
        // The numbers are as old as they were; the failed attempt is newer.
        XCTAssertEqual(entry.snapshot?.updatedAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(entry.lastAttempt, currentTime)
        XCTAssertNotEqual(entry.lastAttempt, entry.lastSuccessfulRefresh)
    }

    /// Nothing before and nothing now: recorded with a reason, so "never asked"
    /// can be told from "asked and could not find out".
    func testAFirstFailureRecordsAReasonRatherThanAZero() async {
        let script = ScriptedStrategy.Script([.failure(UsageFetchError(.credentialsExpired))])
        let store = store(script)

        let entry = await store.refresh(key: key, account: .providerDefault, userInitiated: true)

        XCTAssertEqual(entry.snapshot?.unavailable, .credentialsRejected)
        XCTAssertFalse(entry.snapshot?.hasQuota ?? true)
        XCTAssertNil(entry.snapshot?.mostConstrainedWindow)
    }

    func testEveryStrategySkippedReadsAsNoCredentials() async {
        let script = ScriptedStrategy.Script([])
        let store = store(script, available: false)

        let entry = await store.refresh(key: key, account: .providerDefault, userInitiated: true)

        XCTAssertEqual(entry.snapshot?.unavailable, .noCredentials)
        XCTAssertEqual(script.calls, 0)
    }

    // MARK: - Scheduling

    func testRefreshIfDueDoesNothingWhenItIsNotDue() async {
        let script = ScriptedStrategy.Script([
            .success(snapshot(used: 20, at: 1_700_000_000)),
            .success(snapshot(used: 40, at: 1_700_000_000)),
        ])
        let store = store(script)

        await store.refreshIfDue(key: key, account: .providerDefault, activity: .active)
        XCTAssertEqual(script.calls, 1)

        // A minute later, well inside the active interval.
        currentTime = currentTime.addingTimeInterval(60)
        await store.refreshIfDue(key: key, account: .providerDefault, activity: .active)
        XCTAssertEqual(script.calls, 1)

        currentTime = currentTime.addingTimeInterval(UsageRefreshPolicy.activeInterval)
        await store.refreshIfDue(key: key, account: .providerDefault, activity: .active)
        XCTAssertEqual(script.calls, 2)
    }

    /// Several views asking at once is the ordinary case, and each of them
    /// spawning its own probe would be three processes to answer one question.
    func testConcurrentRefreshesCollapseIntoOne() async {
        let script = ScriptedStrategy.Script([
            .success(snapshot(used: 20, at: 1_700_000_000)),
            .success(snapshot(used: 99, at: 1_700_000_000)),
        ])
        let store = store(script)

        async let first = store.refresh(key: key, account: .providerDefault, userInitiated: false)
        async let second = store.refresh(key: key, account: .providerDefault, userInitiated: false)
        async let third = store.refresh(key: key, account: .providerDefault, userInitiated: false)
        let entries = await [first, second, third]

        XCTAssertEqual(script.calls, 1)
        XCTAssertEqual(Set(entries.map { $0.snapshot?.primaryWindow?.usedPercent }), [20])
    }

    // MARK: - Unsupported providers

    /// A plain terminal has no usage and never will. That is a gap in this
    /// layer rather than a problem with the account, and saying which is which
    /// keeps "unavailable" meaningful.
    func testAProviderWithNoRoutesSaysSo() async {
        let store = UsageStore(providers: [], clock: { self.currentTime })
        let terminalKey = UsageKey(provider: .terminal, accountID: nil)

        XCTAssertFalse(store.isSupported(.terminal))
        let entry = await store.refresh(key: terminalKey, account: .providerDefault, userInitiated: true)
        XCTAssertEqual(entry.snapshot?.unavailable, .providerUnsupported)
    }

    // MARK: - Accounts

    /// Two profiles of one provider have separate limits; that is the entire
    /// reason the account dimension exists. Sharing a snapshot between them
    /// would attach one login's numbers to the other's name.
    func testTwoAccountsOfOneProviderAreCachedSeparately() async {
        let first = UUID()
        let second = UUID()
        let script = ScriptedStrategy.Script([
            .success(snapshot(used: 10, at: 1_700_000_000)),
            .success(snapshot(used: 90, at: 1_700_000_000)),
        ])
        let store = store(script)

        await store.refresh(
            key: UsageKey(provider: .codex, accountID: first),
            account: UsageAccountContext(accountID: first), userInitiated: true
        )
        await store.refresh(
            key: UsageKey(provider: .codex, accountID: second),
            account: UsageAccountContext(accountID: second), userInitiated: true
        )

        XCTAssertEqual(
            store.snapshot(for: UsageKey(provider: .codex, accountID: first))?.primaryWindow?.usedPercent, 10
        )
        XCTAssertEqual(
            store.snapshot(for: UsageKey(provider: .codex, accountID: second))?.primaryWindow?.usedPercent, 90
        )
    }

    // MARK: - Diagnostics

    func testDiagnosticsNameTheRoutesAndCarryNoSecrets() async {
        let script = ScriptedStrategy.Script([.success(snapshot(used: 20, at: 1_700_000_000))])
        let store = store(script)
        await store.refresh(key: key, account: .providerDefault, userInitiated: true)

        let text = store.diagnostics(for: key)
        XCTAssertTrue(text.contains("codexOAuthAPI"))
        XCTAssertTrue(text.contains("80% remaining"))
        XCTAssertFalse(text.lowercased().contains("bearer"))
    }
}

// MARK: - Account isolation

/// Which config directory each provider asks about.
final class UsageAccountIsolationTests: XCTestCase {

    /// An Uncoil account profile *is* a separate `CODEX_HOME` — that is how the
    /// app isolates two logins at launch — so usage has to be read from the
    /// same directory. The default home would put one login's numbers under the
    /// other's name, which is the one mistake here nobody could see being made.
    func testANamedCodexAccountReadsItsOwnHome() {
        let provider = CodexUsageProvider(
            homeDirectory: URL(fileURLWithPath: "/Users/x"), environment: [:]
        )
        let isolated = URL(fileURLWithPath: "/Users/x/profiles/codex/work")
        XCTAssertEqual(
            provider.codexHome(for: UsageAccountContext(configDirectory: isolated)), isolated
        )
        XCTAssertEqual(
            provider.codexHome(for: .providerDefault).path, "/Users/x/.codex"
        )
    }

    func testTheCodexHomeEnvironmentOverrideIsHonoured() {
        let provider = CodexUsageProvider(
            homeDirectory: URL(fileURLWithPath: "/Users/x"),
            environment: ["CODEX_HOME": "/elsewhere/codex"]
        )
        XCTAssertEqual(provider.codexHome(for: .providerDefault).path, "/elsewhere/codex")
    }

    func testANamedClaudeAccountReadsItsOwnConfigDirectory() {
        let provider = ClaudeUsageProvider(
            probeDirectory: URL(fileURLWithPath: "/tmp/probe"),
            homeDirectory: URL(fileURLWithPath: "/Users/x")
        )
        let isolated = URL(fileURLWithPath: "/Users/x/profiles/claude/work")
        XCTAssertEqual(
            provider.claudeHome(for: UsageAccountContext(configDirectory: isolated)), isolated
        )
        XCTAssertEqual(provider.claudeHome(for: .providerDefault).path, "/Users/x/.claude")
    }

    /// The web-session route is absent unless something supplies a cookie, so
    /// the browser is never reached for on its own.
    func testTheClaudeWebRouteIsAbsentUnlessACookieIsSupplied() {
        let without = ClaudeUsageProvider(probeDirectory: URL(fileURLWithPath: "/tmp/probe"))
        XCTAssertFalse(
            without.strategies(for: .providerDefault).contains { $0.source == .claudeWebSession }
        )

        let with = ClaudeUsageProvider(
            probeDirectory: URL(fileURLWithPath: "/tmp/probe"),
            webSessionKey: { "cookie" }
        )
        XCTAssertTrue(
            with.strategies(for: .providerDefault).contains { $0.source == .claudeWebSession }
        )
    }

    /// The CLI is asked before the API, and this is the assertion that keeps it
    /// that way.
    ///
    /// Order is the whole of the fix: the API route is the one that goes
    /// looking for a credential, and looking is what raised a password prompt
    /// on a timer and reported an identity from whatever it found. The CLI
    /// reads its own login and asks nobody.
    func testTheClaudeCLIIsAskedBeforeTheAPI() {
        let provider = ClaudeUsageProvider(
            probeDirectory: URL(fileURLWithPath: "/tmp/probe"),
            homeDirectory: URL(fileURLWithPath: "/Users/x"),
            webSessionKey: { "cookie" }
        )
        for userInitiated in [true, false] {
            let sources = provider
                .strategies(for: .providerDefault, userInitiated: userInitiated)
                .map(\.source)
            XCTAssertEqual(
                sources, [.claudeCLIProbe, .claudeOAuthAPI, .claudeWebSession],
                "userInitiated: \(userInitiated)"
            )
        }
    }

    /// The Keychain item is not scoped to a config directory, so it can only
    /// answer for the default account. Reading it for a named profile would
    /// report the default account's usage under another name.
    func testTheKeychainIsOnlyConsultedForTheDefaultAccount() {
        let provider = ClaudeUsageProvider(
            probeDirectory: URL(fileURLWithPath: "/tmp/probe"),
            homeDirectory: URL(fileURLWithPath: "/Users/x")
        )
        let named = provider.strategies(
            for: UsageAccountContext(configDirectory: URL(fileURLWithPath: "/Users/x/profiles/claude/work"))
        )
        let oauth = named.compactMap { $0 as? ClaudeOAuthUsageStrategy }.first
        XCTAssertEqual(oauth?.usesDefaultHome, false)

        let standard = provider.strategies(for: .providerDefault)
            .compactMap { $0 as? ClaudeOAuthUsageStrategy }.first
        XCTAssertEqual(standard?.usesDefaultHome, true)
    }

    /// The allowlist is the point: a usage monitor that can be pointed at an
    /// arbitrary Keychain service is a credential reader with a friendly name.
    func testOnlyAllowlistedKeychainServicesCanBeRead() {
        XCTAssertNil(UsageCredentials.readKeychainString(service: "login"))
        XCTAssertNil(UsageCredentials.readKeychainString(service: "com.apple.something"))
        XCTAssertTrue(UsageCredentials.allowedKeychainServices.contains("Claude Code-credentials"))
    }

    /// Claude Code's login lives in the Keychain under its own name, so macOS
    /// asks before handing it to Uncoil — and that dialog is exactly what a
    /// refresh on a timer must never raise. The permission is tied to the user
    /// having asked, not to the route being convenient.
    func testATimedRefreshIsNeverGivenPermissionToPrompt() {
        let provider = ClaudeUsageProvider(
            probeDirectory: URL(fileURLWithPath: "/tmp/probe"),
            homeDirectory: URL(fileURLWithPath: "/nonexistent")
        )
        let timed = provider.strategies(for: .providerDefault, userInitiated: false)
            .compactMap { $0 as? ClaudeOAuthUsageStrategy }.first
        XCTAssertEqual(timed?.allowKeychain, false)
        // Without permission to ask it still offers itself for the default
        // account, because it reads the Keychain silently: macOS answers only
        // where the user already chose "Always Allow", and never shows a dialog.
        XCTAssertEqual(timed?.isAvailable(), true)

        let asked = provider.strategies(for: .providerDefault, userInitiated: true)
            .compactMap { $0 as? ClaudeOAuthUsageStrategy }.first
        XCTAssertEqual(asked?.allowKeychain, true)
    }

    /// The CLI route is what a background refresh actually uses, so it must not
    /// be gated on anything the user has to answer.
    func testTheCLIRouteNeedsNoPermission() {
        let provider = ClaudeUsageProvider(
            probeDirectory: URL(fileURLWithPath: "/tmp/probe"),
            locateBinary: { _ in "/bin/echo" }
        )
        let cli = provider.strategies(for: .providerDefault, userInitiated: false)
            .compactMap { $0 as? ClaudeCLIUsageStrategy }.first
        XCTAssertEqual(cli?.isAvailable(), true)
    }
}

// MARK: - The trust question

extension UsageStoreTests {
    /// The CLI stops on the folder trust question and the Keychain fallback
    /// then finds nothing. The explanation must be the trust question — the
    /// one thing the user can fix in a click — not a Keychain they were never
    /// going to be asked about on a timer.
    func testTrustFailureWinsOverKeychainMiss() async {
        let cli = ScriptedStrategy.Script([.failure(UsageFetchError(.workspaceTrustRequired, detail: "fixture"))])
        let keychain = ScriptedStrategy.Script([.failure(UsageFetchError(.credentialsMissing, detail: "Keychain not readable"))])
        let store = UsageStore(
            providers: [StubProvider(provider: .claude) {
                [ScriptedStrategy(source: .claudeCLIProbe, script: cli),
                 ScriptedStrategy(source: .claudeOAuthAPI, script: keychain)]
            }],
            clock: { Date(timeIntervalSince1970: 1_700_000_000) }
        )
        let claude = UsageKey(provider: .claude, accountID: nil)

        let entry = await store.refresh(key: claude, account: .providerDefault, userInitiated: false)

        XCTAssertEqual(keychain.calls, 1, "the fallback is still tried")
        XCTAssertEqual(entry.snapshot?.unavailable, .workspaceTrustRequired)
        XCTAssertTrue(entry.snapshot?.error?.hasPrefix("workspaceTrustRequired") ?? false)
        XCTAssertFalse(entry.refresh.authenticationBlocked)
        XCTAssertEqual(store.probeHealth(for: claude), .trustRequired(claude))
        XCTAssertEqual(store.trustRequiredKeys, [claude])
        XCTAssertTrue(store.diagnostics(for: claude).contains("probe_health=trustRequired"))
    }

    /// With numbers already held, the stale marker carries the trust reason.
    func testAStaleSnapshotExplainsTheTrustQuestion() async {
        let cli = ScriptedStrategy.Script([
            .success(snapshot(used: 20, at: 1_700_000_000)),
            .failure(UsageFetchError(.workspaceTrustRequired)),
        ])
        let keychain = ScriptedStrategy.Script([.failure(UsageFetchError(.credentialsMissing))])
        let store = UsageStore(
            providers: [StubProvider(provider: .claude) {
                [ScriptedStrategy(source: .claudeCLIProbe, script: cli),
                 ScriptedStrategy(source: .claudeOAuthAPI, script: keychain)]
            }],
            clock: { Date(timeIntervalSince1970: 1_700_000_000) }
        )
        let claude = UsageKey(provider: .claude, accountID: nil)
        await store.refresh(key: claude, account: .providerDefault, userInitiated: true)
        let entry = await store.refresh(key: claude, account: .providerDefault, userInitiated: true)

        XCTAssertTrue(entry.isStale)
        XCTAssertTrue(entry.error?.hasPrefix("workspaceTrustRequired") ?? false, entry.error ?? "nil")
        XCTAssertTrue(UsageTrustRepair.isOffered(for: entry, key: claude))
    }
}
