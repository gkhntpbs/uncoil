import Foundation

// How much one device talks to the Mac, counted in fixed windows, so the
// Mac's `companion.log` can say "watch: 47 requests, 5 streams, 5 closes in
// 5 min" instead of leaving someone to count lines.
//
// Pure and Foundation-only: the Mac's unit suite covers the roll-over.

/// One device's traffic in the current window. `record` returns the summary
/// of the window it just closed, once, when a request lands after the window
/// is over — so a device that goes quiet writes nothing more.
struct CompanionTrafficWindow: Equatable, Sendable {
    enum Kind: Sendable {
        /// Any request that named this device (signed or not).
        case request
        /// An event stream opened.
        case stream
        /// An event stream closed, either side.
        case close
        /// A `GET /v1/poll`.
        case poll
    }

    struct Summary: Equatable, Sendable {
        var requests = 0
        var streams = 0
        var closes = 0
        var polls = 0
        var minutes: Int

        /// "47 requests, 5 streams, 5 closes, 0 polls in 5 min"
        var text: String {
            "\(requests) requests, \(streams) streams, \(closes) closes, \(polls) polls in \(minutes) min"
        }
    }

    static let defaultLength: TimeInterval = 5 * 60

    let length: TimeInterval
    private(set) var startedAt: Date?
    private(set) var current: Summary

    init(length: TimeInterval = defaultLength) {
        self.length = length
        current = Summary(minutes: Int((length / 60).rounded()))
    }

    /// Counts one thing; returns the finished window's summary when this
    /// call started a new one.
    mutating func record(_ kind: Kind, at now: Date) -> Summary? {
        var finished: Summary?
        if let startedAt {
            if now.timeIntervalSince(startedAt) >= length || now < startedAt {
                finished = current
                self.startedAt = now
                current = Summary(minutes: current.minutes)
            }
        } else {
            startedAt = now
        }
        switch kind {
        case .request: current.requests += 1
        case .stream: current.streams += 1
        case .close: current.closes += 1
        case .poll:
            current.polls += 1
            current.requests += 1
        }
        return finished
    }
}
