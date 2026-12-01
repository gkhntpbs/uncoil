import Foundation

/// The pairing window: a six-digit code that is valid for a few minutes and
/// a few guesses.
///
/// Pure state with an injected clock and code source, so expiry and the
/// attempt limit are asserted directly. A code that runs out of attempts is
/// replaced by a fresh one (the user reads the new one off the screen); after a
/// few replacements the window closes and has to be opened again by hand, so a
/// device on the network guessing in a loop gets a bounded number of tries per
/// click, not per code.
struct CompanionPairingWindow: Equatable {
    static let lifetime: TimeInterval = 5 * 60
    static let attemptsPerCode = 5
    static let codesPerWindow = 3

    enum Outcome: Equatable {
        case accepted
        /// Wrong code; `remaining` guesses are left on this code.
        case rejected(remaining: Int)
        /// Wrong code, and it was the last guess: a new code replaced it.
        case regenerated
        /// No pairing window open (never opened, closed, or used up).
        case closed
        case expired
    }

    private(set) var code: String?
    private(set) var expiresAt: Date?
    private(set) var attemptsLeft = 0
    private(set) var codesIssued = 0

    init() {}

    var isOpen: Bool { code != nil }

    func isExpired(now: Date) -> Bool {
        guard let expiresAt else { return false }
        return now >= expiresAt
    }

    /// Opens (or reopens) the window with a fresh code.
    mutating func open(now: Date, makeCode: () -> String = CompanionSecurity.pairingCode) {
        codesIssued = 0
        issue(now: now, makeCode: makeCode)
    }

    mutating func close() {
        code = nil
        expiresAt = nil
        attemptsLeft = 0
    }

    /// Checks a guess. Constant-time against the code; any outcome other than
    /// `.rejected` with guesses left changes or closes the window.
    mutating func attempt(
        _ guess: String,
        now: Date,
        makeCode: () -> String = CompanionSecurity.pairingCode
    ) -> Outcome {
        guard let code else { return .closed }
        if isExpired(now: now) {
            close()
            return .expired
        }
        let normalized = guess.filter(\.isNumber)
        if normalized.count == CompanionWire.pairingCodeLength,
           CompanionSecurity.constantTimeEqual(normalized, code) {
            close()
            return .accepted
        }
        attemptsLeft -= 1
        guard attemptsLeft <= 0 else { return .rejected(remaining: attemptsLeft) }
        guard codesIssued < Self.codesPerWindow else {
            close()
            return .closed
        }
        issue(now: now, makeCode: makeCode)
        return .regenerated
    }

    private mutating func issue(now: Date, makeCode: () -> String) {
        code = makeCode()
        expiresAt = now.addingTimeInterval(Self.lifetime)
        attemptsLeft = Self.attemptsPerCode
        codesIssued += 1
    }
}

/// A sliding-window counter per remote address, for the pairing route.
///
/// Separate from the window's own attempt limit: that one bounds guesses per
/// code, this one bounds how fast any one host may knock at all — including
/// with requests too malformed to count as a guess.
struct CompanionRateLimiter: Equatable {
    var limit: Int
    var window: TimeInterval
    private var hits: [String: [Date]] = [:]

    init(limit: Int = 5, window: TimeInterval = 60) {
        self.limit = limit
        self.window = window
    }

    /// The hits recorded for a key, oldest first.
    func hits(for key: String) -> [Date] { hits[key] ?? [] }

    /// Records a hit and says whether it is allowed.
    mutating func allow(_ key: String, now: Date) -> Bool {
        var recent = (hits[key] ?? []).filter { now.timeIntervalSince($0) < window }
        guard recent.count < limit else {
            hits[key] = recent
            return false
        }
        recent.append(now)
        hits[key] = recent
        // Keep the table from growing with every address that ever knocked.
        if hits.count > 256 {
            hits = hits.filter { !$0.value.isEmpty && now.timeIntervalSince($0.value.last!) < window }
        }
        return true
    }
}
