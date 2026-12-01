import Foundation

// The watch's side of the actions — what it remembers, and what it says about
// an answer — kept pure and Foundation-only so the Mac's unit suite runs the
// same code the watch does.

/// A flag that is true for exactly one claim, ever.
///
/// The first claim records the flag *before* it answers yes, so what the
/// claim guards (the Return to App tip) is shown once however it is then
/// dismissed — a button, the sheet's close button, a swipe, the app going
/// away. A flag that was only written by a "Got It" button was never written
/// when the sheet was closed any other way, and came back on every connect.
struct CompanionOnceFlag {
    let key: String
    let defaults: UserDefaults

    init(key: String, defaults: UserDefaults = .standard) {
        self.key = key
        self.defaults = defaults
    }

    var isClaimed: Bool { defaults.bool(forKey: key) }

    /// True the first time it is called, false on every call after —
    /// including after a relaunch.
    func claim() -> Bool {
        guard !isClaimed else { return false }
        defaults.set(true, forKey: key)
        return true
    }
}

/// A usage refresh asked for from the watch, from the tap to the figures.
///
/// The Mac answers at once and the figures follow on the stream, throttled,
/// so the progress lasts until a report newer than the tap arrives — or
/// gives up after `timeout`, leaving whatever is on screen.
struct CompanionRefreshProgress: Equatable {
    static let timeout: TimeInterval = 90

    enum Phase: Equatable {
        case idle
        /// The request is on its way.
        case requesting
        /// The Mac is reading this many accounts.
        case refreshing(since: Date, accounts: Int)
        /// A short line to show instead of the time, until `until`.
        case note(String, until: Date)
    }

    private(set) var phase: Phase = .idle

    var isBusy: Bool {
        switch phase {
        case .requesting, .refreshing: true
        case .idle, .note: false
        }
    }

    mutating func requested() {
        phase = .requesting
    }

    /// The Mac's answer to the request.
    mutating func answered(_ outcome: CompanionBridgeClient.ActionOutcome, now: Date) {
        switch outcome {
        case .accepted(let answer):
            let accounts = answer.accounts ?? 0
            phase = accounts > 0
                ? .refreshing(since: now, accounts: accounts)
                : .note("Up to date — nothing to refresh now", until: now.addingTimeInterval(6))
        case .refused(let status, let message, let retryAfter):
            let text = status == 429
                ? "Refreshed moments ago. Try again in \(retryAfter ?? 60) s"
                : message
            phase = .note(text, until: now.addingTimeInterval(6))
        }
    }

    mutating func failed(_ message: String, now: Date) {
        phase = .note(message, until: now.addingTimeInterval(6))
    }

    /// A report arrived. One newer than the tap ends the progress.
    mutating func received(_ report: CompanionUsageReport) {
        guard case .refreshing(let since, _) = phase else { return }
        if report.accounts.contains(where: { $0.updatedAt >= since }) { phase = .idle }
    }

    /// Time passes: notes fade, a refresh that never came back gives up.
    mutating func tick(now: Date) {
        switch phase {
        case .refreshing(let since, _) where now.timeIntervalSince(since) >= Self.timeout:
            phase = .note("No new figures yet", until: now.addingTimeInterval(6))
        case .note(_, let until) where now >= until:
            phase = .idle
        default:
            break
        }
    }

    /// "Updated 12 s ago", "Updated 4 min ago" — of the newest figures.
    static func updatedText(_ report: CompanionUsageReport?, now: Date) -> String? {
        guard let newest = report?.accounts.filter({ $0.unavailable == nil }).map(\.updatedAt).max() else { return nil }
        let seconds = max(0, Int(now.timeIntervalSince(newest)))
        if seconds < 5 { return "Updated just now" }
        if seconds < 60 { return "Updated \(seconds) s ago" }
        if seconds < 3600 { return "Updated \(seconds / 60) min ago" }
        return "Updated \(seconds / 3600) h ago"
    }
}

/// What the watch says after an answer or a reply.
enum CompanionActionFeedback: Equatable {
    case working
    case done(String)
    case failed(String)

    static func permission(_ outcome: CompanionBridgeClient.ActionOutcome, decision: CompanionPermissionDecision) -> Self {
        switch outcome {
        case .accepted:
            return .done(decision == .allow ? "Allowed" : "Denied")
        case .refused(let status, let message, _):
            switch status {
            case 404, 410: return .failed("No longer waiting — answered or withdrawn")
            case 403: return .failed("Not allowed from this watch. Turn it on in Uncoil on the Mac.")
            case 429: return .failed("Too many answers. Wait a minute.")
            default: return .failed(message)
            }
        }
    }

    static func reply(_ outcome: CompanionBridgeClient.ActionOutcome, text: String) -> Self {
        switch outcome {
        case .accepted:
            return .done("Sent “\(text)”")
        case .refused(let status, let message, _):
            switch status {
            case 409: return .failed(message == "the session is not running" ? "The session is not running" : "The session is no longer waiting")
            case 403: return .failed("Not allowed from this watch. Turn it on in Uncoil on the Mac.")
            case 404: return .failed("That reply or session is gone on the Mac")
            case 429: return .failed("Too many replies. Wait a minute.")
            default: return .failed(message)
            }
        }
    }
}

/// One permission request as the watch shows it — bound to the Mac's handle
/// for that request at the moment it is shown.
///
/// The watch answers exactly the request it showed. It never looks up
/// "whatever is pending in that session now": if the request it showed was
/// answered at the Mac and the agent asked something else since, the old
/// handle is gone and the answer comes back "No longer waiting", instead of
/// landing on a request the user never saw.
struct CompanionPermissionTarget: Equatable, Identifiable, Sendable {
    var sessionID: String
    /// The Mac's random handle (`CompanionAttentionItem.requestID`).
    var requestID: String
    /// What the agent asks to do, when the Mac sent it.
    var summary: String?

    var id: String { requestID }

    /// Notification `userInfo` keys.
    static let sessionKey = "sessionID"
    static let requestKey = "requestID"
    static let summaryKey = "requestSummary"

    init(sessionID: String, requestID: String, summary: String? = nil) {
        self.sessionID = sessionID
        self.requestID = requestID
        self.summary = summary
    }

    /// The request an attention row shows, if this watch may answer it.
    init?(item: CompanionAttentionItem) {
        guard item.kind == .permission, let requestID = item.requestID, !requestID.isEmpty else { return nil }
        self.init(sessionID: item.sessionID, requestID: requestID, summary: item.requestSummary)
    }

    /// What a notification carries, so its Allow and Deny answer this
    /// request and no other.
    var userInfo: [String: String] {
        var info = [Self.sessionKey: sessionID, Self.requestKey: requestID]
        if let summary { info[Self.summaryKey] = summary }
        return info
    }

    /// The request a notification was posted for; nil for one that names no
    /// request (posted before this version, or for a watch that may not
    /// answer).
    init?(userInfo: [AnyHashable: Any]) {
        guard let sessionID = userInfo[Self.sessionKey] as? String,
              let requestID = userInfo[Self.requestKey] as? String, !requestID.isEmpty
        else { return nil }
        self.init(sessionID: sessionID, requestID: requestID, summary: userInfo[Self.summaryKey] as? String)
    }

    /// The Allow confirmation's text: which session, what it asks to do if
    /// the Mac said, and what Allow means.
    func confirmation(session detail: String) -> String {
        if let summary, !summary.isEmpty {
            return "\(detail)\n\(summary)\nThe agent goes ahead once."
        }
        return "\(detail). The agent goes ahead once."
    }
}
