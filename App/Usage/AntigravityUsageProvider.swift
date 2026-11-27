import Foundation

/// Usage for Antigravity CLI — best effort, and honest about it.
///
/// Antigravity documents no usage API; the only place its quota is drawn is
/// the TUI's `/usage` panel (alias `/quota`) and `/credits`. A probe that
/// reads that panel is built on the same `ProbeTerminal` seam as Claude's, in
/// an Uncoil-owned folder, and types nothing but `/usage`, `/credits` and
/// `/exit` — read-only by construction.
///
/// The rule that decides what this returns today: a parser is written only
/// from recorded real screens checked into `Tests/Fixtures/antigravity/`. No
/// recording exists yet, so `AntigravityUsagePanelParser.recordedLayouts` is
/// empty, the probe is not started at all, and the answer is
/// `.providerUnsupported` — never a guessed figure, and never 0 %.
struct AntigravityUsageProvider: UsageProvider {
    var provider: AgentProvider { .antigravity }
    var homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    var environment: [String: String] = ProcessInfo.processInfo.environment
    var clock: () -> Date = Date.init

    func strategies(for account: UsageAccountContext, userInitiated: Bool) -> [UsageFetchStrategy] {
        [
            AntigravityCLIPanelStrategy(
                settingsURL: homeDirectory.appendingPathComponent(".gemini/antigravity-cli/settings.json"),
                environment: environment,
                accountID: account.accountID,
                clock: clock
            ),
        ]
    }
}

/// How Antigravity CLI authenticates, read from its own settings.
///
/// `modelProvider: "gemini"` with `GEMINI_API_KEY` is the API-key mode; the
/// quota panel describes a Google account's plan and has nothing to say there.
enum AntigravityAuthMode: Equatable {
    case googleAccount
    case apiKey

    static func read(settingsAt url: URL, environment: [String: String]) -> AntigravityAuthMode {
        if let data = FileManager.default.contents(atPath: url.path),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let provider = object["modelProvider"] as? String,
           provider.lowercased() == "gemini" {
            return .apiKey
        }
        return .googleAccount
    }
}

/// Reads a recorded `/usage` panel. Deliberately empty until one is recorded.
enum AntigravityUsagePanelParser {
    /// The CLI versions whose panel layout has a fixture and a parser. Adding
    /// one is adding a recording under `Tests/Fixtures/antigravity/` and the
    /// code that reads it — in that order.
    static let recordedLayouts: [String] = []

    /// A snapshot from the drawn screen, or nil when the layout is not one a
    /// recording vouches for. Nil is "unavailable", never zero.
    static func snapshot(
        fromScreen screen: String,
        accountID: UUID?,
        now: Date
    ) -> UsageSnapshot? {
        guard !recordedLayouts.isEmpty else { return nil }
        return nil
    }
}

struct AntigravityCLIPanelStrategy: UsageFetchStrategy {
    var settingsURL: URL
    var environment: [String: String]
    var accountID: UUID?
    var clock: () -> Date

    var source: UsageSource { .antigravityCLIPanel }

    func isAvailable() -> Bool { true }

    func fetch() async throws -> UsageSnapshot {
        if AntigravityAuthMode.read(settingsAt: settingsURL, environment: environment) == .apiKey {
            throw UsageFetchError(.authenticationTypeUnsupported, detail: "modelProvider gemini")
        }
        guard !AntigravityUsagePanelParser.recordedLayouts.isEmpty else {
            // No recording, no parser, no probe: starting the CLI to read a
            // screen nobody can parse would cost a process for nothing.
            return .unavailable(
                provider: .antigravity,
                accountID: accountID,
                reason: .providerUnsupported,
                source: source,
                updatedAt: clock()
            )
        }
        // Reached only once a recorded layout exists; until then the line
        // above answers. An unparsed screen is a transient failure.
        throw UsageFetchError(.malformedResponse, detail: "panel layout not recognised")
    }
}

/// The probe's conversation with the CLI, over any `ProbeTerminal`.
///
/// Types `/usage`, then `/credits`, then `/exit` — nothing else, so the probe
/// cannot ask the agent to do anything. Kept terminal-agnostic so the script is
/// tested against a scripted screen, and kept unused by the strategy until a
/// recorded layout exists to parse what it reads.
enum AntigravityUsageProbe {
    static let commands = ["/usage", "/credits", "/exit"]

    static func converse(
        on terminal: ProbeTerminal,
        timeout: TimeInterval,
        quietPeriod: TimeInterval,
        now: () -> Date = Date.init
    ) -> String {
        let deadline = now().addingTimeInterval(timeout)
        // The first screen — a prompt, or a first-run question the probe does
        // not answer.
        _ = terminal.read(until: { _ in false }, deadline: min(deadline, now().addingTimeInterval(quietPeriod)))
        for command in commands.dropLast() {
            terminal.write(command + "\r")
            let before = terminal.output
            _ = terminal.read(
                until: { $0.count > before.count && $0 != before },
                deadline: min(deadline, now().addingTimeInterval(quietPeriod * 4))
            )
            _ = terminal.read(until: { _ in false }, deadline: min(deadline, now().addingTimeInterval(quietPeriod)))
        }
        terminal.write((commands.last ?? "/exit") + "\r")
        return terminal.output
    }
}
