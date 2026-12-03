import Foundation
import WatchKit

/// Background time from watchOS, so the event stream survives the wrist
/// going down and another app coming to the front.
///
/// watchOS suspends an ordinary app soon after it leaves the screen, and a
/// suspended app's stream is dead. An extended runtime session of the
/// *physical-therapy* type (`WKBackgroundModes` in Info.plist) keeps the app
/// running in the background for up to an hour, without a special
/// entitlement. A session can only be started while the app is active and only
/// one runs at a time, so `CompanionBackgroundRuntimePlanner` decides on each
/// activation whether to start one or swap the running one for a fresh hour.
/// An hour after Uncoil was last opened the session ends and the app is
/// suspended as before; the next time it opens, it starts again.
@MainActor
final class WatchBackgroundRuntime: NSObject, WKExtendedRuntimeSessionDelegate {
    /// One line per thing that happened, for the connection log.
    var onLog: (String) -> Void = { _ in }
    /// The session state changed: running or not, and until when.
    var onChange: () -> Void = {}

    private var session: WKExtendedRuntimeSession?
    /// A renewal ends one session and starts the next at once; if watchOS
    /// has not let go of the first yet, the start is tried once more.
    private var retriedAfterRenew = false

    var isRunning: Bool { session?.state == .running }

    /// When the running session ends, if one runs.
    var expiresAt: Date? { isRunning ? session?.expirationDate : nil }

    /// Applies the planner's decision for the current state.
    func update(enabled: Bool, paired: Bool, active: Bool, now: Date = Date()) {
        let action = CompanionBackgroundRuntimePlanner.decide(
            enabled: enabled, paired: paired, active: active,
            running: isRunning || session?.state == .scheduled,
            expiresAt: expiresAt, now: now
        )
        switch action {
        case .keep:
            break
        case .start:
            start()
        case .renew:
            onLog("background time: renewing for another hour")
            end()
            retriedAfterRenew = false
            start()
        case .stop:
            onLog("background time: switched off")
            end()
        }
    }

    private func start() {
        // A session that is no longer running is spent; a new one is needed.
        let next = WKExtendedRuntimeSession()
        next.delegate = self
        session = next
        next.start()
    }

    private func end() {
        guard let session else { return }
        self.session = nil
        session.delegate = nil
        if session.state == .running || session.state == .scheduled { session.invalidate() }
        onChange()
    }

    // MARK: WKExtendedRuntimeSessionDelegate

    nonisolated func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        let ends = extendedRuntimeSession.expirationDate
        Task { @MainActor in
            guard extendedRuntimeSession === self.session else { return }
            let until = ends.map { Self.time.string(from: $0) } ?? "?"
            self.onLog("background time: started, until \(until)")
            self.onChange()
        }
    }

    nonisolated func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        Task { @MainActor in
            guard extendedRuntimeSession === self.session else { return }
            self.onLog("background time: ends soon; open Uncoil to renew")
        }
    }

    nonisolated func extendedRuntimeSession(
        _ extendedRuntimeSession: WKExtendedRuntimeSession,
        didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
        error: Error?
    ) {
        let text = Self.describe(reason, error: error)
        Task { @MainActor in
            guard extendedRuntimeSession === self.session else { return }
            self.session = nil
            self.onLog("background time: ended — \(text)")
            self.onChange()
            if reason == .sessionInProgress, !self.retriedAfterRenew {
                self.retriedAfterRenew = true
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if self.session == nil, WKApplication.shared().applicationState == .active { self.start() }
            }
        }
    }

    nonisolated static func describe(_ reason: WKExtendedRuntimeSessionInvalidationReason, error: Error?) -> String {
        switch reason {
        case .none: return "ended by the app"
        case .sessionInProgress: return "another session was already running"
        case .expired: return "the hour is up"
        case .resignedFrontmost: return "the app left the screen"
        case .suppressedBySystem: return "watchOS does not allow it right now"
        case .error: return error.map { "error: \($0.localizedDescription)" } ?? "error"
        @unknown default: return "reason \(reason.rawValue)"
        }
    }

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()
}
