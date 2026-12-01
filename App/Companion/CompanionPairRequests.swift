import Foundation

/// One request to pair by approval, as the Mac keeps it.
///
/// The request id is the device's secret — whoever knows it collects the
/// token — so it never appears in the UI, a notification body or a log; the
/// UI refers to a request by `handle`, a separate random id of the Mac's own.
struct CompanionPendingPair: Equatable, Identifiable, Sendable {
    /// The Mac's own id for the request: what the UI and the notification's
    /// Allow / Deny actions name it by.
    var handle: UUID
    var requestID: String
    var deviceName: String
    var kind: CompanionDeviceKind
    var confirmationCode: String
    /// The asking host, for display and rate limiting only.
    var remote: String
    var createdAt: Date
    var expiresAt: Date
    var state: CompanionApprovalState

    var id: UUID { handle }
}

/// Pending and recently answered pairing requests. Pure state with an
/// injected clock, so expiry, limits and the one-time token are asserted
/// directly.
///
/// The life of a request: `pending` until someone clicks Allow or Deny on the
/// Mac, or it expires. Allowed, it waits — still within its lifetime — for the
/// device to collect its token; the first collection registers the device and
/// hands the token out, and every later poll reads `consumed`. Denied, expired
/// and consumed requests are kept a little while, so the device can read what
/// happened, and then forgotten.
struct CompanionPairRequestQueue: Equatable {
    static let lifetime: TimeInterval = 2 * 60
    /// After an Allow, how long the device has to collect its token, counted
    /// from the click (the request's own expiry is extended if shorter).
    static let collectWindow: TimeInterval = 60
    /// How long a finished request is remembered, so a poll reads its state.
    static let linger: TimeInterval = 60
    /// At most this many waiting for an answer at once.
    static let maxPending = 4

    enum SubmitOutcome: Equatable {
        case created(CompanionPendingPair)
        /// The same request posted again (a retry): its current state.
        case existing(CompanionPendingPair)
        /// The id is taken by a different request.
        case conflict
        /// Too many requests are already waiting.
        case full
    }

    enum PollOutcome: Equatable {
        case unknown
        case state(CompanionPendingPair)
        /// Allowed and not yet collected: register the device now. The request
        /// is already marked consumed.
        case collect(CompanionPendingPair)
    }

    private(set) var requests: [CompanionPendingPair] = []

    init() {}

    /// Waiting for an answer, oldest first.
    func pending(now: Date) -> [CompanionPendingPair] {
        requests.filter { $0.state == .pending && now < $0.expiresAt }
    }

    mutating func submit(
        requestID: String,
        deviceName: String,
        kind: CompanionDeviceKind,
        publicNonce: String,
        remote: String,
        now: Date,
        makeHandle: () -> UUID = UUID.init
    ) -> SubmitOutcome {
        prune(now: now)
        let code = CompanionApprovalCode.confirmationCode(requestID: requestID, publicNonce: publicNonce)
        if let index = requests.firstIndex(where: {
            CompanionSecurity.constantTimeEqual($0.requestID, requestID)
        }) {
            let existing = requests[index]
            guard existing.confirmationCode == code, existing.deviceName == deviceName, existing.kind == kind else {
                return .conflict
            }
            return .existing(existing)
        }
        guard pending(now: now).count < Self.maxPending else { return .full }
        let request = CompanionPendingPair(
            handle: makeHandle(),
            requestID: requestID,
            deviceName: deviceName,
            kind: kind,
            confirmationCode: code,
            remote: remote,
            createdAt: now,
            expiresAt: now.addingTimeInterval(Self.lifetime),
            state: .pending
        )
        requests.append(request)
        return .created(request)
    }

    /// The device asks where its request stands. Allowed and uncollected is
    /// answered once with `.collect`; from then on it reads `consumed`.
    mutating func poll(requestID: String, now: Date) -> PollOutcome {
        prune(now: now)
        guard let index = requests.firstIndex(where: { CompanionSecurity.constantTimeEqual($0.requestID, requestID) })
        else { return .unknown }
        if requests[index].state == .approved {
            requests[index].state = .consumed
            requests[index].expiresAt = now
            return .collect(requests[index])
        }
        return .state(requests[index])
    }

    /// Allow, from the Mac's UI or a notification. Only a pending request
    /// that has not expired can be allowed.
    @discardableResult
    mutating func approve(handle: UUID, now: Date) -> Bool {
        prune(now: now)
        guard let index = requests.firstIndex(where: { $0.handle == handle }),
              requests[index].state == .pending, now < requests[index].expiresAt
        else { return false }
        requests[index].state = .approved
        requests[index].expiresAt = max(requests[index].expiresAt, now.addingTimeInterval(Self.collectWindow))
        return true
    }

    @discardableResult
    mutating func deny(handle: UUID, now: Date) -> Bool {
        prune(now: now)
        guard let index = requests.firstIndex(where: { $0.handle == handle }),
              requests[index].state == .pending
        else { return false }
        requests[index].state = .denied
        requests[index].expiresAt = now
        return true
    }

    /// Records that the device could not be added after an Allow.
    mutating func markFailed(handle: UUID) {
        guard let index = requests.firstIndex(where: { $0.handle == handle }) else { return }
        requests[index].state = .failed
    }

    /// Turns overdue requests into `expired` (an allowed one that was never
    /// collected included — its token was never made) and forgets finished
    /// ones once they have lingered. Returns the handles that just expired.
    @discardableResult
    mutating func prune(now: Date) -> [UUID] {
        var expired: [UUID] = []
        for index in requests.indices where now >= requests[index].expiresAt {
            switch requests[index].state {
            case .pending, .approved:
                requests[index].state = .expired
                expired.append(requests[index].handle)
            default:
                break
            }
        }
        requests.removeAll { $0.state.isFinal && now >= $0.expiresAt.addingTimeInterval(Self.linger) }
        return expired
    }

    /// Everything goes: the bridge stopped.
    mutating func removeAll() {
        requests.removeAll()
    }
}
