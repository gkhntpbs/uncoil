import Foundation

/// One stretch of time an agent — or, for manual corrections, the user — spent
/// on a project.
///
/// The activity records are the foundation Economics stands on: every duration,
/// valuation and allocation is computed from them on read and never stored. A
/// span records what was observed (the agent's raw status), not what it is
/// worth, so the rules that interpret it can change and the whole history can
/// be recomputed from the same facts.
///
/// Human time is *not* stored as spans when it is measured: it is derived from
/// raw `HumanSignal`s at read time, so the idle window is a policy, not a fact
/// baked into history. Only manual human corrections are spans.
struct ActivitySpan: Codable, Equatable, Identifiable {
    enum Actor: String, Codable {
        case human
        case agent
    }

    /// How the span came to exist.
    enum Source: String, Codable {
        /// Recorded by Uncoil from events it observed.
        case measured
        /// Entered or corrected by the user. Overrides measured time within
        /// its interval.
        case manual
        /// Brought in from outside Uncoil.
        case imported
    }

    /// What ended the span. Anything but `transition`/`manual` means the end
    /// is the best evidence available, not an observed event.
    enum ClosedBy: String, Codable {
        /// The session changed status: the end was observed.
        case transition
        /// Uncoil quit cleanly.
        case shutdown
        /// The Mac went to sleep, the screen locked, or the user switched away.
        case pause
        /// Found open at launch after a crash: closed at its last checkpoint.
        case recovery
        case manual
    }

    var id: UUID = UUID()
    var actor: Actor
    var source: Source = .measured
    var projectID: UUID
    var sessionID: UUID?
    var provider: AgentProvider?
    /// The Uncoil account profile the session ran under, when known.
    var accountID: UUID?
    var modelID: String?
    /// The raw `AgentSessionStatus` for agent spans. Kept raw so
    /// classification (`AgentEffortClass`) can change without a migration.
    var state: String
    var start: Date
    var end: Date
    var closedBy: ClosedBy = .transition
    var note: String?

    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
    var interval: DateInterval { DateInterval(start: start, end: max(start, end)) }

    /// True when the end was not observed but reconstructed.
    var isEstimatedEnd: Bool { closedBy == .recovery }
}

/// A raw sign that the user was at work: a prompt sent, a keystroke typed.
///
/// Signals are stored as they happen (throttled); human time is computed from
/// them at read time with an idle window. A `break` signal — sleep, screen
/// lock, quitting — ends whatever window is open, so time never runs across it.
struct HumanSignal: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case prompt
        case keystroke
        case interaction
        /// Ends the open window: sleep, lock, quit.
        case `break`
    }

    var id: UUID = UUID()
    var at: Date
    var kind: Kind
    /// nil only for `break`.
    var projectID: UUID?
    var sessionID: UUID?
}

/// How an agent status counts toward effort.
enum AgentEffortClass: String, Codable, CaseIterable {
    /// Thinking or running tools: the agent is doing the work.
    case active
    /// Sub-agents or a background command are working for it.
    case background
    /// Blocked on the user — a permission or an answer.
    case waiting

    /// nil for statuses that are not effort (idle, done, gone, or not known —
    /// a span is never opened on a guess).
    init?(status: AgentSessionStatus) {
        switch status {
        case .thinking, .running: self = .active
        case .waitingForSubagents, .waitingForBackground: self = .background
        case .waitingForPermission, .waitingForInput: self = .waiting
        case .unknown, .idle, .completed, .suspended, .hibernated, .terminated: return nil
        }
    }

    init?(rawStatus: String) {
        guard let status = AgentSessionStatus(rawValue: rawStatus) else { return nil }
        self.init(status: status)
    }
}
