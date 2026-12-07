import Foundation

/// A stretch of human time attributed to one project.
struct HumanInterval: Equatable {
    var projectID: UUID
    var interval: DateInterval
    var source: ActivitySpan.Source
}

/// The rules that turn raw activity into durations. Pure: the same records
/// and policy give the same answer, every time.
struct ActivityPolicy: Equatable {
    /// How long one human signal counts for when no other follows it. Applied
    /// at read time, so changing it re-reads all history consistently.
    var idleWindow: TimeInterval = 5 * 60

    static let standard = ActivityPolicy()
}

/// Durations for one scope (a project, or everything) over one range.
struct ActivitySummary: Equatable {
    /// Wall time during which the user or at least one agent was at work.
    var elapsed: TimeInterval = 0
    /// The user's own time. Never more than the wall clock: parallel agents
    /// cannot inflate it.
    var human: TimeInterval = 0
    /// Of `human`, the part that came from manual corrections.
    var humanManual: TimeInterval = 0
    /// Agent-hours: each session's active time, summed. Two agents working
    /// for an hour are two agent-hours.
    var agentActiveSum: TimeInterval = 0
    /// Wall time covered by at least one active agent.
    var agentActiveWall: TimeInterval = 0
    var agentBackground: TimeInterval = 0
    var agentWaiting: TimeInterval = 0
    /// Active agent time per provider (summed, like `agentActiveSum`).
    var agentActiveByProvider: [AgentProvider: TimeInterval] = [:]
    /// Of the agent time, the part whose end was reconstructed after a crash.
    var agentEstimatedEnd: TimeInterval = 0
}

enum ActivityCalculator {
    // MARK: - Human time

    /// Human time from raw signals and manual corrections.
    ///
    /// Each signal counts from its moment until the idle window runs out or
    /// the next signal arrives, whichever is first — so there is only ever one
    /// window open, and switching projects hands the time over instead of
    /// counting it twice. A `break` signal ends the window. Manual spans then
    /// win over measured time wherever they overlap.
    static func humanIntervals(
        signals: [HumanSignal],
        manual: [ActivitySpan],
        policy: ActivityPolicy = .standard
    ) -> [HumanInterval] {
        let sorted = signals.sorted { $0.at < $1.at }
        var measured: [HumanInterval] = []
        for (index, signal) in sorted.enumerated() {
            guard signal.kind != .break, let project = signal.projectID else { continue }
            var end = signal.at.addingTimeInterval(policy.idleWindow)
            if index + 1 < sorted.count { end = min(end, sorted[index + 1].at) }
            guard end > signal.at else { continue }
            let next = DateInterval(start: signal.at, end: end)
            if var last = measured.last, last.projectID == project, last.interval.end == next.start {
                last.interval = DateInterval(start: last.interval.start, end: next.end)
                measured[measured.count - 1] = last
            } else {
                measured.append(HumanInterval(projectID: project, interval: next, source: .measured))
            }
        }

        // Manual spans among themselves: the later-starting one is clipped to
        // whatever the earlier ones left, so they never overlap either.
        var manualIntervals: [HumanInterval] = []
        for span in manual.filter({ $0.actor == .human }).sorted(by: { $0.start < $1.start }) {
            let pieces = subtract([span.interval], manualIntervals.map(\.interval))
            manualIntervals += pieces.map {
                HumanInterval(projectID: span.projectID, interval: $0, source: span.source)
            }
        }
        let cut = manualIntervals.map(\.interval)
        var result = manualIntervals
        for item in measured {
            result += subtract([item.interval], cut).map {
                HumanInterval(projectID: item.projectID, interval: $0, source: .measured)
            }
        }
        return result.sorted { $0.interval.start < $1.interval.start }
    }

    // MARK: - Summary

    /// Everything clipped to `range`. `projectID` nil summarises all projects.
    static func summary(
        spans: [ActivitySpan],
        signals: [HumanSignal],
        range: DateInterval,
        projectID: UUID? = nil,
        policy: ActivityPolicy = .standard
    ) -> ActivitySummary {
        summary(spans: spans, signals: signals, range: range, projects: projectID.map { [$0] }, policy: policy)
    }

    /// Everything clipped to `range`, for a set of projects; nil is all of
    /// them. Human windows are worked out over every project first, so time
    /// handed to a project outside the set still ends a window inside it.
    static func summary(
        spans: [ActivitySpan],
        signals: [HumanSignal],
        range: DateInterval,
        projects: Set<UUID>?,
        policy: ActivityPolicy = .standard
    ) -> ActivitySummary {
        let inScope: (UUID) -> Bool = { projects?.contains($0) ?? true }
        var summary = ActivitySummary()

        let human = humanIntervals(
            signals: signals,
            manual: spans.filter { $0.actor == .human && $0.source != .measured },
            policy: policy
        )
        .filter { inScope($0.projectID) }
        .compactMap { item -> HumanInterval? in
            guard let clipped = clip(item.interval, to: range) else { return nil }
            return HumanInterval(projectID: item.projectID, interval: clipped, source: item.source)
        }
        summary.human = human.reduce(0) { $0 + $1.interval.duration }
        summary.humanManual = human.filter { $0.source != .measured }.reduce(0) { $0 + $1.interval.duration }

        var activeIntervals: [DateInterval] = []
        var allIntervals: [DateInterval] = human.map(\.interval)
        for span in spans where span.actor == .agent && inScope(span.projectID) {
            guard let effort = AgentEffortClass(rawStatus: span.state),
                  let clipped = clip(span.interval, to: range) else { continue }
            let duration = clipped.duration
            if span.isEstimatedEnd { summary.agentEstimatedEnd += duration }
            switch effort {
            case .active:
                summary.agentActiveSum += duration
                activeIntervals.append(clipped)
                allIntervals.append(clipped)
                if let provider = span.provider {
                    summary.agentActiveByProvider[provider, default: 0] += duration
                }
            case .background:
                summary.agentBackground += duration
                allIntervals.append(clipped)
            case .waiting:
                summary.agentWaiting += duration
            }
        }
        summary.agentActiveWall = unionDuration(activeIntervals)
        summary.elapsed = unionDuration(allIntervals)
        return summary
    }

    // MARK: - Interval arithmetic

    static func clip(_ interval: DateInterval, to range: DateInterval) -> DateInterval? {
        let start = max(interval.start, range.start)
        let end = min(interval.end, range.end)
        return end > start ? DateInterval(start: start, end: end) : nil
    }

    /// Merged, non-overlapping cover of `intervals`.
    static func union(_ intervals: [DateInterval]) -> [DateInterval] {
        var merged: [DateInterval] = []
        for interval in intervals.sorted(by: { $0.start < $1.start }) where interval.duration > 0 {
            if let last = merged.last, interval.start <= last.end {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
            } else {
                merged.append(interval)
            }
        }
        return merged
    }

    static func unionDuration(_ intervals: [DateInterval]) -> TimeInterval {
        union(intervals).reduce(0) { $0 + $1.duration }
    }

    /// `base` with every part covered by `cuts` removed.
    static func subtract(_ base: [DateInterval], _ cuts: [DateInterval]) -> [DateInterval] {
        var pieces = base
        for cut in union(cuts) {
            pieces = pieces.flatMap { piece -> [DateInterval] in
                guard cut.start < piece.end, cut.end > piece.start else { return [piece] }
                var out: [DateInterval] = []
                if piece.start < cut.start { out.append(DateInterval(start: piece.start, end: cut.start)) }
                if cut.end < piece.end { out.append(DateInterval(start: cut.end, end: piece.end)) }
                return out
            }
        }
        return pieces
    }
}
