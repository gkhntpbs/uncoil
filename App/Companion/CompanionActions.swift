import Foundation

// What a paired device may ask the Mac to do, beyond reading.
//
// Three routes, each narrow:
//
// - `POST /v1/usage/refresh` re-reads usage within the usage store's own
//   policy. It changes no session and needs no switch.
// - `POST /v1/permissions/{requestID}` answers one pending permission request
//   — only one a session asked Uncoil itself (a structured session), never
//   keystrokes into a terminal.
// - `POST /v1/sessions/{sessionID}/reply` sends one of the Mac's own preset
//   replies to a session waiting for input, through the same path the prompt
//   bar uses.
//
// The last two are off until the user turns them on in Settings and grants
// the device in the device list; every attempt, refused or not, is written to
// the audit log with the device's id. Nothing here reaches `control.sock`, a
// shell, or text a device made up.

/// A permission request a session is waiting on, as the app sees it.
struct CompanionPendingApproval: Equatable, Sendable {
    var sessionID: UUID
    /// The provider's approval id (`AgentApproval.id`) — never sent to a device.
    var approvalID: String
    /// The decisions the agent offered, in its words (`accept`, `decline`, …).
    var decisions: [String]
    /// What the agent asks to do, as the approval panel shows it (the tool
    /// and its command). Only ever shown to a device that may answer, and
    /// never with names hidden.
    var summary: String? = nil
}

/// The line a watch shows in its Allow confirmation: what the request is
/// for, as the Mac has it. One line, no control or format characters (a
/// right-to-left override could make a command read as something else),
/// whitespace collapsed, at most `maxLength` characters.
enum CompanionApprovalSummary {
    static let maxLength = 80

    static func clean(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let refused: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator,
                                                     .surrogate, .privateUse, .unassigned]
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = true
        for scalar in raw.unicodeScalars {
            let category = scalar.properties.generalCategory
            if refused.contains(category) || scalar.properties.isWhitespace {
                if !lastWasSpace { scalars.append(" ") }
                lastWasSpace = true
                continue
            }
            scalars.append(scalar)
            lastWasSpace = false
        }
        let line = String(scalars).trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        return line.count > maxLength ? String(line.prefix(maxLength - 1)) + "…" : line
    }

    /// The approval panel's own words: its title, and the detail (usually
    /// the command) after it.
    static func make(title: String, detail: String?) -> String? {
        let parts = [title, detail ?? ""].compactMap(clean)
        return parts.isEmpty ? nil : clean(parts.joined(separator: ": "))
    }
}

/// The agent decision a device's answer stands for. A device can allow once
/// or deny; "for the whole session" stays a decision made at the Mac.
enum CompanionDecisionMapping {
    static func providerDecision(_ decision: CompanionPermissionDecision, offered: [String]) -> String? {
        let wanted = decision == .allow ? "accept" : "decline"
        return offered.contains(wanted) ? wanted : nil
    }
}

/// The handles devices answer permission requests by.
///
/// Each pending approval gets a random 128-bit handle of the Mac's own the
/// first time a device is told about it. The handle lives exactly as long as
/// the approval: once it is answered — here, at the Mac, or withdrawn by the
/// agent — the next sync forgets it, and a request naming it finds nothing.
struct CompanionPermissionLedger: Equatable {
    private struct Key: Hashable {
        var sessionID: UUID
        var approvalID: String
    }

    private var handles: [Key: String] = [:]

    /// Keeps the handles of approvals still pending, drops the rest.
    mutating func sync(_ pending: [CompanionPendingApproval]) {
        let live = Set(pending.map { Key(sessionID: $0.sessionID, approvalID: $0.approvalID) })
        handles = handles.filter { live.contains($0.key) }
    }

    /// The handle for a pending approval, made on first use.
    mutating func handle(for approval: CompanionPendingApproval) -> String {
        let key = Key(sessionID: approval.sessionID, approvalID: approval.approvalID)
        if let existing = handles[key] { return existing }
        let handle = CompanionSecurity.base64URL(CompanionSecurity.randomBytes(16))
        handles[key] = handle
        return handle
    }

    /// The pending approval a handle names, if it still is pending.
    func resolve(_ handle: String, in pending: [CompanionPendingApproval]) -> CompanionPendingApproval? {
        guard let key = handles.first(where: { CompanionSecurity.constantTimeEqual($0.value, handle) })?.key else {
            return nil
        }
        return pending.first { $0.sessionID == key.sessionID && $0.approvalID == key.approvalID }
    }

    /// An answered approval's handle is spent at once, before the next sync.
    mutating func forget(_ approval: CompanionPendingApproval) {
        handles[Key(sessionID: approval.sessionID, approvalID: approval.approvalID)] = nil
    }

    var count: Int { handles.count }
}

/// Nonces already used, per device, for as long as a replay could matter.
struct CompanionNonceLedger: Equatable {
    static let lifetime: TimeInterval = 15 * 60
    static let capacity = 1024

    private var seen: [String: Date] = [:]

    /// Records the nonce and says whether it was fresh. False is a replay.
    mutating func use(_ nonce: String, device: UUID, now: Date) -> Bool {
        seen = seen.filter { now.timeIntervalSince($0.value) < Self.lifetime }
        let key = "\(device.uuidString):\(nonce)"
        guard seen[key] == nil else { return false }
        if seen.count >= Self.capacity, let oldest = seen.min(by: { $0.value < $1.value })?.key {
            seen[oldest] = nil
        }
        seen[key] = now
        return true
    }
}

/// What happened to a preset reply.
enum CompanionReplyOutcome: Equatable, Sendable {
    /// Handed to the session's input path.
    case sent
    /// Another reply to this session is still being delivered, or was
    /// delivered and the session has not moved on yet.
    case inFlight
    /// The session is not waiting for input right now — or Uncoil cannot be
    /// sure it is (see `CompanionReplyEligibility`).
    case notWaiting
    /// The session is not running.
    case notRunning
    /// No such session.
    case unknownSession
}

/// One line for the audit log: what a device asked, and what the Mac did.
struct CompanionAuditEntry: Equatable, Sendable {
    var deviceID: UUID
    /// `usage.refresh`, `permission.allow`, `permission.deny`, `session.reply`.
    var action: String
    /// The session it was about, if any.
    var target: String?
    /// `allow` when it was carried out, `deny` when refused, `error` when it
    /// was allowed and failed.
    var decision: String
    var errorCode: String?
    var argKeys: [String] = []
    /// What is safe to record: the preset id, the number of accounts.
    var detail: String?
}

/// Which accounts a refresh asked for from a device may read now.
///
/// The usage store's own rules stand: a credential the provider refused waits
/// out its block, an account failing in a row waits out its backoff — a watch
/// is not a person at the Mac clicking Refresh, so it never clears either.
/// And an account read in the last minute is not read again.
enum CompanionUsageRefreshPlanner {
    static let minimumGap: TimeInterval = 60

    static func mayRefresh(_ entry: UsageEntry, now: Date) -> Bool {
        guard !entry.isRefreshing else { return false }
        let state = entry.refresh
        guard let last = state.lastAttempt else { return true }
        if state.authenticationBlocked || state.consecutiveFailures > 0 {
            // The policy's own next attempt: the block's retry or the backoff.
            guard let next = UsageRefreshPolicy.nextRefresh(state: state, activity: .active) else { return false }
            return now >= next
        }
        return now.timeIntervalSince(last) >= minimumGap
    }

    static func plan(_ entries: [(key: UsageKey, entry: UsageEntry)], now: Date) -> [UsageKey] {
        entries.filter { mayRefresh($0.entry, now: now) }.map(\.key)
    }
}

// MARK: - The routes

extension CompanionBridge {
    /// One per device every minute. There is no overall bound: the planner's
    /// `minimumGap` already keeps any account from being read more than once
    /// a minute, whoever asks.
    static let usageRefreshInterval: TimeInterval = 60
    /// Permission answers per device, and overall, per minute.
    static let permissionLimit = 10
    static let permissionGlobalLimit = 20
    /// Preset replies per device, and overall, per minute.
    static let replyLimit = 6
    static let replyGlobalLimit = 12

    /// Whether this device may answer permission requests now.
    func mayAnswerPermissions(_ device: CompanionDevice) -> Bool {
        actionSettings().allowPermissionAnswers && device.mayAnswerPermissions && answerApproval != nil
    }

    /// Whether this device may send preset replies now.
    func maySendReplies(_ device: CompanionDevice) -> Bool {
        actionSettings().allowQuickReplies && device.mayQuickReply && sendReply != nil
    }

    /// `/v1/status`'s attention list as this device may see it: permission
    /// requests it may answer carry their handle (and, names allowed, what
    /// the agent asks to do), input sessions it may reply to say so.
    func attention(for device: CompanionDevice, redact: Bool) -> [CompanionAttentionItem] {
        var items = attentionSnapshot(redact)
        if mayAnswerPermissions(device) {
            let pending = pendingApprovals()
            permissionLedger.sync(pending)
            for index in items.indices where items[index].kind == .permission {
                guard let id = UUID(uuidString: items[index].sessionID),
                      let approval = pending.first(where: { $0.sessionID == id }),
                      CompanionDecisionMapping.providerDecision(.deny, offered: approval.decisions) != nil
                        || CompanionDecisionMapping.providerDecision(.allow, offered: approval.decisions) != nil
                else { continue }
                items[index].requestID = permissionLedger.handle(for: approval)
                if !redact { items[index].requestSummary = CompanionApprovalSummary.clean(approval.summary) }
            }
        }
        if maySendReplies(device), !actionSettings().quickReplyPresets.isEmpty {
            for index in items.indices where items[index].kind == .input {
                guard let id = UUID(uuidString: items[index].sessionID) else { continue }
                if canReply(id) { items[index].canReply = true }
            }
        }
        return items
    }

    /// The capabilities this device is told about.
    func capabilities(for device: CompanionDevice) -> [String] {
        var list = capabilities
        if mayAnswerPermissions(device) { list.append(CompanionWire.capabilityPermissions) }
        if maySendReplies(device), !actionSettings().quickReplyPresets.isEmpty {
            list.append(CompanionWire.capabilityQuickReplies)
        }
        return list
    }

    private func record(_ entry: CompanionAuditEntry) {
        audit(entry)
    }

    /// A refusal goes to the audit log through `auditThrottle`: a device
    /// knocking in a loop cannot grow the log without bound.
    private func refuse(
        _ status: Int, _ message: String, device: CompanionDevice, action: String, target: String?,
        code: String, argKeys: [String] = [], retryAfter: Int? = nil
    ) -> CompanionHTTPResponse {
        let entry = CompanionAuditEntry(deviceID: device.id, action: action, target: target, decision: "deny",
                                        errorCode: code, argKeys: argKeys)
        for line in auditThrottle.admit(entry, now: clock()) { record(line) }
        var response = CompanionHTTPResponse.error(status, message)
        if let retryAfter { response.headers.append(("Retry-After", String(retryAfter))) }
        return response
    }

    /// The device behind an action request — which must be signed. A bearer
    /// token is refused here even when it is valid: it crossed the network
    /// in the clear, and whoever saw it must not be able to act with it.
    private func actingDevice(
        _ request: CompanionHTTPRequest, action: String, target: String?, argKeys: [String] = []
    ) -> (device: CompanionDevice?, refusal: CompanionHTTPResponse) {
        let auth = authorize(request)
        guard let device = auth.device else { return (nil, auth.failure) }
        guard auth.signed else {
            return (nil, refuse(403, "actions need a signed request; update Uncoil on this device",
                                device: device, action: action, target: target,
                                code: "signature_required", argKeys: argKeys))
        }
        return (device, auth.failure)
    }

    /// `POST /v1/usage/refresh`.
    func usageRefreshRoute(_ request: CompanionHTTPRequest) -> CompanionHTTPResponse {
        let action = "usage.refresh"
        let acting = actingDevice(request, action: action, target: nil)
        guard let device = acting.device else { return acting.refusal }
        guard let refreshUsage else { return .error(404, "not found") }
        let now = clock()
        devices.touch(device.id, now: now)
        if let wait = usageRefreshLimiter.wait(device.id.uuidString, now: now) {
            return refuse(429, "refreshed moments ago; wait a minute", device: device, action: action,
                          target: nil, code: "rate_limited", retryAfter: wait)
        }
        usageRefreshLimiter.hit(device.id.uuidString, now: now)
        let count = refreshUsage()
        record(CompanionAuditEntry(deviceID: device.id, action: action, target: nil, decision: "allow",
                                   detail: "accounts=\(count)"))
        return .json(202, CompanionActionResponse(state: "refreshing", accounts: count))
    }

    /// `POST /v1/permissions/{requestID}`.
    func permissionRoute(_ request: CompanionHTTPRequest, handle: String) -> CompanionHTTPResponse {
        let body = try? JSONDecoder().decode(CompanionPermissionAnswer.self, from: request.body)
        let action = body.map { "permission.\($0.decision.rawValue)" } ?? "permission.answer"
        let keys = ["decision", "nonce"]
        let acting = actingDevice(request, action: action, target: nil, argKeys: keys)
        guard let device = acting.device else { return acting.refusal }
        let now = clock()
        devices.touch(device.id, now: now)
        guard actionSettings().allowPermissionAnswers, answerApproval != nil else {
            return refuse(403, "answering permission requests from a device is off on the Mac",
                          device: device, action: action, target: nil, code: "feature_off", argKeys: keys)
        }
        guard device.mayAnswerPermissions else {
            return refuse(403, "this device may not answer permission requests; allow it in the device list on the Mac",
                          device: device, action: action, target: nil, code: "device_not_granted", argKeys: keys)
        }
        guard permissionLimiter.allow(device.id.uuidString, now: now), permissionGlobalLimiter.allow("*", now: now) else {
            return refuse(429, "too many answers; wait a minute", device: device, action: action, target: nil,
                          code: "rate_limited", argKeys: keys, retryAfter: 60)
        }
        guard let body, CompanionNonce.isValid(body.nonce), CompanionNonce.isValid(handle) else {
            return refuse(400, "expected {\"decision\": \"allow\"|\"deny\", \"nonce\"}", device: device,
                          action: action, target: nil, code: "invalid_argument", argKeys: keys)
        }
        guard nonceLedger.use(body.nonce, device: device.id, now: now) else {
            return refuse(409, "this request was already sent", device: device, action: action, target: nil,
                          code: "replayed", argKeys: keys)
        }
        let pending = pendingApprovals()
        permissionLedger.sync(pending)
        guard let approval = permissionLedger.resolve(handle, in: pending) else {
            return refuse(404, "no pending request with that id; it was answered, withdrawn or never existed",
                          device: device, action: action, target: nil, code: "not_pending", argKeys: keys)
        }
        let target = approval.sessionID.uuidString
        guard let decision = CompanionDecisionMapping.providerDecision(body.decision, offered: approval.decisions) else {
            return refuse(409, "the agent does not offer that answer; answer on the Mac", device: device,
                          action: action, target: target, code: "decision_not_offered", argKeys: keys)
        }
        // Spent whatever happens next: a handle answers one request once.
        permissionLedger.forget(approval)
        guard let answerApproval, answerApproval(approval, decision) else {
            record(CompanionAuditEntry(deviceID: device.id, action: action, target: target, decision: "error",
                                       errorCode: "not_answered", argKeys: keys))
            return .error(410, "the request is no longer waiting")
        }
        record(CompanionAuditEntry(deviceID: device.id, action: action, target: target, decision: "allow",
                                   argKeys: keys, detail: "agent_decision=\(decision)"))
        return .json(200, CompanionActionResponse(state: "answered", decision: body.decision))
    }

    /// `POST /v1/sessions/{sessionID}/reply`.
    func replyRoute(_ request: CompanionHTTPRequest, sessionID raw: String) -> CompanionHTTPResponse {
        let action = "session.reply"
        let keys = ["nonce", "presetID"]
        let target = UUID(uuidString: raw)?.uuidString
        let acting = actingDevice(request, action: action, target: target, argKeys: keys)
        guard let device = acting.device else { return acting.refusal }
        let now = clock()
        devices.touch(device.id, now: now)
        guard actionSettings().allowQuickReplies, sendReply != nil else {
            return refuse(403, "quick replies from a device are off on the Mac", device: device, action: action,
                          target: target, code: "feature_off", argKeys: keys)
        }
        guard device.mayQuickReply else {
            return refuse(403, "this device may not send replies; allow it in the device list on the Mac",
                          device: device, action: action, target: target, code: "device_not_granted", argKeys: keys)
        }
        guard replyLimiter.allow(device.id.uuidString, now: now), replyGlobalLimiter.allow("*", now: now) else {
            return refuse(429, "too many replies; wait a minute", device: device, action: action, target: target,
                          code: "rate_limited", argKeys: keys, retryAfter: 60)
        }
        guard let body = try? JSONDecoder().decode(CompanionQuickReplyRequest.self, from: request.body),
              CompanionNonce.isValid(body.nonce), CompanionQuickReply.isValidID(body.presetID)
        else {
            return refuse(400, "expected {\"presetID\", \"nonce\"}", device: device, action: action,
                          target: target, code: "invalid_argument", argKeys: keys)
        }
        guard nonceLedger.use(body.nonce, device: device.id, now: now) else {
            return refuse(409, "this request was already sent", device: device, action: action, target: target,
                          code: "replayed", argKeys: keys)
        }
        guard let preset = actionSettings().quickReplyPresets.first(where: { $0.id == body.presetID }),
              let text = CompanionQuickReply.sanitize(preset.text)
        else {
            return refuse(404, "no such reply on the Mac", device: device, action: action, target: target,
                          code: "unknown_preset", argKeys: keys)
        }
        guard let sessionID = UUID(uuidString: raw), let sendReply else {
            return refuse(404, "no such session", device: device, action: action, target: nil,
                          code: "unknown_session", argKeys: keys)
        }
        switch sendReply(sessionID, text, device.id) {
        case .sent:
            record(CompanionAuditEntry(deviceID: device.id, action: action, target: target, decision: "allow",
                                       argKeys: keys, detail: "preset=\(preset.id)"))
            return .json(202, CompanionActionResponse(state: "sent"))
        case .inFlight:
            return refuse(409, "a reply to this session is already on its way", device: device, action: action,
                          target: target, code: "reply_in_flight", argKeys: keys)
        case .notWaiting:
            return refuse(409, "the session is not waiting for input", device: device, action: action,
                          target: target, code: "not_waiting", argKeys: keys)
        case .notRunning:
            return refuse(409, "the session is not running", device: device, action: action, target: target,
                          code: "not_running", argKeys: keys)
        case .unknownSession:
            return refuse(404, "no such session", device: device, action: action, target: target,
                          code: "unknown_session", argKeys: keys)
        }
    }
}

extension CompanionRateLimiter {
    /// Seconds until a hit would be allowed, or nil when it would be now.
    /// Unlike `allow`, records nothing.
    func wait(_ key: String, now: Date) -> Int? {
        let recent = (hits(for: key)).filter { now.timeIntervalSince($0) < window }
        guard recent.count >= limit, let oldest = recent.min() else { return nil }
        return max(1, Int((window - now.timeIntervalSince(oldest)).rounded(.up)))
    }

    /// Records a hit without asking.
    mutating func hit(_ key: String, now: Date) {
        _ = allow(key, now: now)
    }
}

/// Whether a preset reply may go to a session now. `.sent` here means "may
/// be sent"; anything else is the reason it may not.
///
/// Only a running session whose status is exactly *waiting for input*, with
/// no permission request open and its input ready — and only where that
/// status can be trusted to mean a plain prompt:
///
/// - `permissionSignal`: the agent reports when it waits on a permission
///   answer. One that never does (Antigravity) can show "waiting for input"
///   while its own permission prompt is on screen, and the Return that ends a
///   reply would pick that prompt's default answer.
/// - `inputPrompt`: positive evidence the agent is at its plain input prompt
///   (Claude Code's `idle_prompt` notification, or a structured session's own
///   protocol), not a notification that merely mentions waiting.
///
/// A terminal agent showing a permission prompt must never get a reply.
enum CompanionReplyEligibility {
    static func decide(
        running: Bool,
        status: AgentSessionStatus,
        hasPendingApproval: Bool,
        ready: Bool,
        permissionSignal: Bool,
        inputPrompt: Bool
    ) -> CompanionReplyOutcome {
        guard running else { return .notRunning }
        guard status == .waitingForInput, !hasPendingApproval, ready, permissionSignal, inputPrompt else {
            return .notWaiting
        }
        return .sent
    }

    /// Whether a session's "waiting for input" can be trusted not to hide a
    /// permission prompt. A structured session asks Uncoil for permission, so
    /// its approvals are visible; a terminal session only when its agent
    /// reports through hooks *and* reports permission waits.
    static func hasReliablePermissionSignal(_ provider: AgentProvider, structured: Bool) -> Bool {
        if structured { return true }
        let descriptor = provider.descriptor
        return descriptor.statusSource == .hooks && descriptor.reportsPermissionWaits
    }
}
