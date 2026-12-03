import XCTest
@testable import Uncoil

// What a paired device may ask the Mac to do: refresh usage, answer a
// permission request, send a preset reply — and the watch's once-only tip.
// Socket-free except the last class, which runs the watch's own client
// against the real listener on loopback.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

// MARK: - The Return to App tip

final class CompanionOnceFlagTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "uncoil.tests.once.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    /// The bug: the flag was written only by the tip's "Got It" button, so a
    /// tip closed any other way came back on every connection. Now the first
    /// claim records it before the tip is shown.
    func testTheTipIsClaimedOnceAcrossReconnectsAndRelaunches() {
        let defaults = freshDefaults()
        let flag = CompanionOnceFlag(key: "watch.returnToAppTipShown", defaults: defaults)
        XCTAssertFalse(flag.isClaimed)
        XCTAssertTrue(flag.claim(), "the first successful connection shows the tip")
        XCTAssertTrue(flag.isClaimed, "recorded before it is shown — whatever closes the sheet")
        for _ in 0..<5 { XCTAssertFalse(flag.claim(), "a reconnect does not show it again") }
        let relaunched = CompanionOnceFlag(key: "watch.returnToAppTipShown", defaults: defaults)
        XCTAssertFalse(relaunched.claim(), "nor does a relaunch")
    }

    func testTheKeyIsTheOneEarlierBuildsWrote() {
        let defaults = freshDefaults()
        defaults.set(true, forKey: "watch.returnToAppTipShown")
        XCTAssertFalse(CompanionOnceFlag(key: "watch.returnToAppTipShown", defaults: defaults).claim(),
                       "a watch that already dismissed the tip with Got It never sees it again")
    }
}

// MARK: - Refresh progress on the watch

final class CompanionRefreshProgressTests: XCTestCase {
    private func report(updatedAt: Date) -> CompanionUsageReport {
        CompanionUsageReport(generatedAt: updatedAt, accounts: [
            CompanionUsageAccount(id: "claude.default", provider: "claude", providerName: "Claude",
                                  windows: [CompanionUsageWindow(kind: .session, title: "S", usedPercent: 10)],
                                  updatedAt: updatedAt),
        ])
    }

    func testProgressLastsUntilNewerFigures() {
        var progress = CompanionRefreshProgress()
        progress.requested()
        XCTAssertTrue(progress.isBusy)
        progress.answered(.accepted(CompanionActionResponse(state: "refreshing", accounts: 2)), now: t0)
        XCTAssertEqual(progress.phase, .refreshing(since: t0, accounts: 2))
        progress.received(report(updatedAt: t0.addingTimeInterval(-30)))
        XCTAssertTrue(progress.isBusy, "figures older than the tap do not end it")
        progress.received(report(updatedAt: t0.addingTimeInterval(4)))
        XCTAssertEqual(progress.phase, .idle)
    }

    func testNothingToRefreshAndRateLimitAreNotesThatFade() {
        var progress = CompanionRefreshProgress()
        progress.answered(.accepted(CompanionActionResponse(state: "refreshing", accounts: 0)), now: t0)
        guard case .note = progress.phase else { return XCTFail("zero accounts is a note") }
        XCTAssertFalse(progress.isBusy)
        progress.tick(now: t0.addingTimeInterval(7))
        XCTAssertEqual(progress.phase, .idle)

        progress.answered(.refused(status: 429, message: "x", retryAfter: 42), now: t0)
        XCTAssertEqual(progress.phase, .note("Refreshed moments ago. Try again in 42 s", until: t0.addingTimeInterval(6)))
    }

    func testARefreshThatNeverComesBackGivesUp() {
        var progress = CompanionRefreshProgress()
        progress.answered(.accepted(CompanionActionResponse(state: "refreshing", accounts: 1)), now: t0)
        progress.tick(now: t0.addingTimeInterval(CompanionRefreshProgress.timeout - 1))
        XCTAssertTrue(progress.isBusy)
        progress.tick(now: t0.addingTimeInterval(CompanionRefreshProgress.timeout))
        XCTAssertFalse(progress.isBusy)
    }

    func testUpdatedText() {
        XCTAssertNil(CompanionRefreshProgress.updatedText(nil, now: t0))
        XCTAssertEqual(CompanionRefreshProgress.updatedText(report(updatedAt: t0), now: t0.addingTimeInterval(2)), "Updated just now")
        XCTAssertEqual(CompanionRefreshProgress.updatedText(report(updatedAt: t0), now: t0.addingTimeInterval(12)), "Updated 12 s ago")
        XCTAssertEqual(CompanionRefreshProgress.updatedText(report(updatedAt: t0), now: t0.addingTimeInterval(250)), "Updated 4 min ago")
    }

    func testFeedbackWording() {
        XCTAssertEqual(CompanionActionFeedback.permission(.accepted(CompanionActionResponse(state: "answered")), decision: .deny),
                       .done("Denied"))
        XCTAssertEqual(CompanionActionFeedback.permission(.refused(status: 404, message: "m", retryAfter: nil), decision: .allow),
                       .failed("No longer waiting — answered or withdrawn"))
        XCTAssertEqual(CompanionActionFeedback.reply(.accepted(CompanionActionResponse(state: "sent")), text: "yes"),
                       .done("Sent “yes”"))
    }
}

// MARK: - Which accounts a refresh from the watch reads

final class CompanionUsageRefreshPlannerTests: XCTestCase {
    private func entry(
        last: Date?, failures: Int = 0, blocked: Bool = false, refreshing: Bool = false
    ) -> UsageEntry {
        UsageEntry(
            snapshot: nil,
            refresh: UsageRefreshState(lastAttempt: last, lastSuccess: nil, consecutiveFailures: failures,
                                       authenticationBlocked: blocked, nextReset: nil),
            attempts: [],
            isRefreshing: refreshing
        )
    }

    func testHealthyAccountsAreReadUnlessReadInTheLastMinute() {
        XCTAssertTrue(CompanionUsageRefreshPlanner.mayRefresh(entry(last: nil), now: t0))
        XCTAssertFalse(CompanionUsageRefreshPlanner.mayRefresh(entry(last: t0.addingTimeInterval(-20)), now: t0))
        XCTAssertTrue(CompanionUsageRefreshPlanner.mayRefresh(entry(last: t0.addingTimeInterval(-61)), now: t0),
                      "sooner than the store's own schedule: that is what the button is for")
        XCTAssertFalse(CompanionUsageRefreshPlanner.mayRefresh(entry(last: nil, refreshing: true), now: t0))
    }

    func testARefusedCredentialWaitsOutItsBlock() {
        let blocked = entry(last: t0.addingTimeInterval(-5 * 60), blocked: true)
        XCTAssertFalse(CompanionUsageRefreshPlanner.mayRefresh(blocked, now: t0), "the watch never clears a block")
        let later = t0.addingTimeInterval(UsageRefreshPolicy.blockedRetryInterval)
        XCTAssertTrue(CompanionUsageRefreshPlanner.mayRefresh(blocked, now: later), "the policy's own retry still happens")
    }

    func testFailingAccountsWaitOutTheirBackoff() {
        let failing = entry(last: t0, failures: 3) // backoff 4 minutes
        XCTAssertFalse(CompanionUsageRefreshPlanner.mayRefresh(failing, now: t0.addingTimeInterval(90)),
                       "past the one-minute gap, still inside the backoff")
        XCTAssertTrue(CompanionUsageRefreshPlanner.mayRefresh(failing, now: t0.addingTimeInterval(4 * 60)))
    }

    func testPlanPicksOnlyTheEligible() {
        let a = UsageKey(provider: .claude, accountID: nil)
        let b = UsageKey(provider: .codex, accountID: nil)
        let c = UsageKey(provider: .gemini, accountID: nil)
        let plan = CompanionUsageRefreshPlanner.plan([
            (a, entry(last: nil)),
            (b, entry(last: t0.addingTimeInterval(-60), blocked: true)),
            (c, entry(last: t0.addingTimeInterval(-600))),
        ], now: t0)
        XCTAssertEqual(plan, [a, c])
    }
}

// MARK: - Presets and grants on the Mac

final class CompanionQuickReplyPresetTests: XCTestCase {
    func testSanitizeRefusesWhatIsNotOneShortLine() {
        XCTAssertEqual(CompanionQuickReply.sanitize("  continue "), "continue")
        XCTAssertNil(CompanionQuickReply.sanitize(""))
        XCTAssertNil(CompanionQuickReply.sanitize("   "))
        XCTAssertNil(CompanionQuickReply.sanitize("yes\nrm -rf ~"), "no newline: it would be Enter")
        XCTAssertNil(CompanionQuickReply.sanitize("yes\r"))
        XCTAssertNil(CompanionQuickReply.sanitize("\u{1B}[201~yes"), "no escape sequences")
        XCTAssertNil(CompanionQuickReply.sanitize("ok\u{0003}"), "no control characters")
        XCTAssertNil(CompanionQuickReply.sanitize("a\u{202E}b"), "no format characters")
        XCTAssertNil(CompanionQuickReply.sanitize(String(repeating: "x", count: CompanionQuickReply.maxLength + 1)))
        XCTAssertNotNil(CompanionQuickReply.sanitize(String(repeating: "x", count: CompanionQuickReply.maxLength)))
        XCTAssertEqual(CompanionQuickReply.sanitize("devam et"), "devam et")
    }

    /// H3: forty visible characters can hide hundreds of scalars.
    func testSanitizeBoundsScalarsAndCombiningMarks() {
        let zalgo = "o" + String(repeating: "\u{0301}", count: 30)
        XCTAssertEqual(zalgo.count, 1, "one visible character")
        XCTAssertNil(CompanionQuickReply.sanitize(zalgo), "a combining-mark flood is refused")
        XCTAssertNil(CompanionQuickReply.sanitize("yes" + String(repeating: "e\u{0301}\u{0302}", count: 30)),
                     "more than \(CompanionQuickReply.maxScalars) scalars within \(CompanionQuickReply.maxLength) characters")
        XCTAssertNotNil(CompanionQuickReply.sanitize("de\u{0301}ja\u{0300} vu"), "ordinary accents pass")
        XCTAssertNotNil(CompanionQuickReply.sanitize("नमस्ते"), "a script that uses marks passes")
        XCTAssertNotNil(CompanionQuickReply.sanitize("tamam, devam"))
    }

    func testDefaultsAndLenientDecoding() throws {
        XCTAssertEqual(CompanionSettings().quickReplies.map(\.text), ["continue", "yes", "no", "stop"])
        XCTAssertFalse(CompanionSettings().allowPermissionAnswers, "off by default")
        XCTAssertFalse(CompanionSettings().allowQuickReplies, "off by default")
        let json = #"""
        {"enabled":true,"allowQuickReplies":true,"quickReplies":[
          {"id":"ok","text":"ok"},{"id":"bad","text":"two\nlines"},{"id":"ok","text":"dup"},
          {"id":"has space","text":"x"},{"id":"go","text":"go on"}]}
        """#
        let decoded = try JSONDecoder().decode(CompanionSettings.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.quickReplies.map(\.id), ["ok", "go"], "invalid, duplicate and badly named presets are dropped")
        XCTAssertFalse(decoded.allowPermissionAnswers)
        let old = try JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"enabled":true}"#.utf8))
        XCTAssertEqual(old.quickReplies, CompanionQuickReply.defaults)
    }

    @MainActor
    func testGrantsAreOffAndPersist() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CompanionDeviceStore(directory: dir)
        let (device, _) = try XCTUnwrap(store.register(name: "Wrist", kind: .watch))
        XCTAssertFalse(device.mayAnswerPermissions)
        XCTAssertFalse(device.mayQuickReply)
        store.setGrants(device.id, answerPermissions: true)
        let reloaded = CompanionDeviceStore(directory: dir)
        XCTAssertEqual(reloaded.devices.first?.mayAnswerPermissions, true)
        XCTAssertEqual(reloaded.devices.first?.mayQuickReply, false)
    }

    func testReplyEligibility() {
        func decide(running: Bool = true, status: AgentSessionStatus = .waitingForInput, approval: Bool = false,
                    ready: Bool = true, signal: Bool = true, prompt: Bool = true) -> CompanionReplyOutcome {
            CompanionReplyEligibility.decide(running: running, status: status, hasPendingApproval: approval,
                                             ready: ready, permissionSignal: signal, inputPrompt: prompt)
        }
        XCTAssertEqual(decide(), .sent)
        XCTAssertEqual(decide(running: false), .notRunning)
        XCTAssertEqual(decide(status: .waitingForPermission), .notWaiting, "a terminal's permission prompt must never get a Return")
        XCTAssertEqual(decide(status: .idle), .notWaiting)
        XCTAssertEqual(decide(status: .running), .notWaiting)
        XCTAssertEqual(decide(approval: true), .notWaiting)
        XCTAssertEqual(decide(ready: false), .notWaiting)
        XCTAssertEqual(decide(signal: false), .notWaiting, "no permission signal: waiting for input may hide a prompt")
        XCTAssertEqual(decide(prompt: false), .notWaiting, "no positive evidence of a plain input prompt")
    }

    /// F1: Antigravity never reports a permission wait, so its "waiting for
    /// input" can hide one; terminal sessions without hooks report nothing.
    func testOnlyAgentsWithAPermissionSignalMayGetReplies() {
        XCTAssertTrue(CompanionReplyEligibility.hasReliablePermissionSignal(.claude, structured: false))
        XCTAssertFalse(CompanionReplyEligibility.hasReliablePermissionSignal(.antigravity, structured: false))
        for provider in [AgentProvider.gemini, .opencode, .grok, .hermes, .cursor, .terminal] {
            XCTAssertFalse(CompanionReplyEligibility.hasReliablePermissionSignal(provider, structured: false), "\(provider)")
        }
        XCTAssertTrue(CompanionReplyEligibility.hasReliablePermissionSignal(.codex, structured: true),
                      "a structured session asks Uncoil itself")
        XCTAssertTrue(CompanionReplyEligibility.hasReliablePermissionSignal(.uncoil, structured: true))
    }

    func testDecisionMappingNeverAllowsForTheSession() {
        XCTAssertEqual(CompanionDecisionMapping.providerDecision(.allow, offered: ["accept", "acceptForSession", "decline"]), "accept")
        XCTAssertEqual(CompanionDecisionMapping.providerDecision(.deny, offered: ["accept", "acceptForSession", "decline"]), "decline")
        XCTAssertNil(CompanionDecisionMapping.providerDecision(.allow, offered: ["acceptForSession", "decline"]))
    }

    func testNonces() {
        let nonce = CompanionNonce.make()
        XCTAssertTrue(CompanionNonce.isValid(nonce))
        XCTAssertNotEqual(nonce, CompanionNonce.make())
        XCTAssertFalse(CompanionNonce.isValid("short"))
        XCTAssertFalse(CompanionNonce.isValid(String(repeating: "a", count: 21)))
        XCTAssertFalse(CompanionNonce.isValid(String(repeating: "a", count: 30) + "/"))
        var ledger = CompanionNonceLedger()
        let device = UUID()
        XCTAssertTrue(ledger.use(nonce, device: device, now: t0))
        XCTAssertFalse(ledger.use(nonce, device: device, now: t0.addingTimeInterval(60)), "replayed")
        XCTAssertTrue(ledger.use(nonce, device: device, now: t0.addingTimeInterval(CompanionNonceLedger.lifetime + 1)),
                      "forgotten once a replay could no longer matter")
    }
}

// MARK: - The routes

@MainActor
final class CompanionActionRouteTests: XCTestCase {
    private var settings = CompanionSettings()
    private var pending: [CompanionPendingApproval] = []
    private var answered: [(CompanionPendingApproval, String)] = []
    private var replies: [(UUID, String)] = []
    private var replyOutcome: CompanionReplyOutcome = .sent
    private var audit: [CompanionAuditEntry] = []
    private var refreshes = 0
    private var now = t0
    private let permissionSession = UUID()
    private let terminalSession = UUID()
    private let inputSession = UUID()

    private func makeBridge() -> CompanionBridge {
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.macName = "Test Mac"
        bridge.clock = { [unowned self] in now }
        bridge.attentionSnapshot = { [unowned self] _ in
            [
                CompanionAttentionItem(sessionID: permissionSession.uuidString, kind: .permission, projectName: "p", sessionTitle: "s"),
                CompanionAttentionItem(sessionID: terminalSession.uuidString, kind: .permission, projectName: "p", sessionTitle: "tui"),
                CompanionAttentionItem(sessionID: inputSession.uuidString, kind: .input, projectName: "p", sessionTitle: "w"),
            ]
        }
        bridge.usageReport = { _ in CompanionUsageReport(generatedAt: t0, accounts: []) }
        bridge.actionSettings = { [unowned self] in settings }
        bridge.pendingApprovals = { [unowned self] in pending }
        bridge.answerApproval = { [unowned self] approval, decision in
            guard pending.contains(approval) else { return false }
            answered.append((approval, decision))
            pending.removeAll { $0 == approval }
            return true
        }
        bridge.canReply = { [unowned self] id in id == inputSession }
        bridge.sendReply = { [unowned self] id, text, _ in
            if replyOutcome == .sent { replies.append((id, text)) }
            return replyOutcome
        }
        bridge.audit = { [unowned self] in audit.append($0) }
        pending = [CompanionPendingApproval(sessionID: permissionSession, approvalID: "item-7-12",
                                            decisions: ["accept", "acceptForSession", "decline"])]
        return bridge
    }

    private func device(_ bridge: CompanionBridge, permissions: Bool = false, replies: Bool = false) throws -> (CompanionDevice, String) {
        let (device, token) = try XCTUnwrap(bridge.devices.register(name: "Wrist", kind: .watch, now: t0))
        bridge.devices.setGrants(device.id, answerPermissions: permissions, quickReplies: replies)
        return (bridge.devices.devices.first { $0.id == device.id }!, token)
    }

    /// Sends a request signed as the device whose token it is — what every
    /// current client does — or, with `bearer`, the way older clients did.
    private func post(_ bridge: CompanionBridge, _ path: String, token: String?, body: Any?,
                      bearer: Bool = false) -> CompanionHTTPResponse {
        var headers: [String: String] = [:]
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        if let token {
            if bearer {
                headers["authorization"] = "Bearer \(token)"
            } else {
                let id = bridge.devices.devices.first { $0.tokenHash == CompanionSecurity.hash(token: token) }?.id
                    ?? UUID()
                let signed = CompanionSigning.headers(
                    credential: CompanionCredential(deviceID: id.uuidString, token: token),
                    method: "POST", path: path, body: data, now: now)
                for (name, value) in signed { headers[name.lowercased()] = value }
            }
        }
        guard case .respond(let response) = bridge.route(
            CompanionHTTPRequest(method: "POST", path: path, headers: headers, body: data), remote: "10.0.0.5"
        ) else { XCTFail("expected a response"); return CompanionHTTPResponse(status: 0) }
        return response
    }

    private func status(_ bridge: CompanionBridge, token: String) throws -> CompanionStatus {
        guard case .respond(let response) = bridge.route(
            CompanionHTTPRequest(method: "GET", path: "/v1/status", headers: ["authorization": "Bearer \(token)"], body: Data()),
            remote: "10.0.0.5"
        ) else { throw XCTSkip("no response") }
        return try CompanionWire.makeDecoder().decode(CompanionStatus.self, from: response.body)
    }

    private func answer(_ bridge: CompanionBridge, token: String?, handle: String, _ decision: String = "allow",
                        nonce: String = CompanionNonce.make()) -> CompanionHTTPResponse {
        post(bridge, "/v1/permissions/\(handle)", token: token, body: ["decision": decision, "nonce": nonce])
    }

    // Usage refresh

    func testUsageRefreshNeedsATokenAndTheRefresher() throws {
        let bridge = makeBridge()
        let (_, token) = try device(bridge)
        XCTAssertEqual(post(bridge, "/v1/usage/refresh", token: nil, body: [:]).status, 401)
        XCTAssertEqual(post(bridge, "/v1/usage/refresh", token: token, body: [:]).status, 404, "not wired: not offered")
        XCTAssertFalse(try status(bridge, token: token).capabilities.contains("usageRefresh"))
        bridge.refreshUsage = { [unowned self] in refreshes += 1; return 3 }
        XCTAssertTrue(try status(bridge, token: token).capabilities.contains("usageRefresh"))
        let accepted = post(bridge, "/v1/usage/refresh", token: token, body: [:])
        XCTAssertEqual(accepted.status, 202, "answers at once; the figures follow on the stream")
        XCTAssertEqual(try CompanionWire.makeDecoder().decode(CompanionActionResponse.self, from: accepted.body),
                       CompanionActionResponse(state: "refreshing", accounts: 3))
        XCTAssertEqual(refreshes, 1)
    }

    /// F5: one device's refresh does not lock the others out; the
    /// planner's minimum gap is what bounds the provider reads.
    func testUsageRefreshIsLimitedPerDeviceOnly() throws {
        let bridge = makeBridge()
        bridge.refreshUsage = { [unowned self] in refreshes += 1; return 1 }
        let (_, first) = try device(bridge)
        let (_, second) = try device(bridge)
        XCTAssertEqual(post(bridge, "/v1/usage/refresh", token: first, body: [:]).status, 202)
        now = t0.addingTimeInterval(20)
        let limited = post(bridge, "/v1/usage/refresh", token: first, body: [:])
        XCTAssertEqual(limited.status, 429)
        XCTAssertEqual(limited.headers.first { $0.0 == "Retry-After" }?.1, "40")
        XCTAssertEqual(post(bridge, "/v1/usage/refresh", token: second, body: [:]).status, 202,
                       "another device is not starved by the first")
        XCTAssertEqual(refreshes, 2)
        now = t0.addingTimeInterval(61)
        XCTAssertEqual(post(bridge, "/v1/usage/refresh", token: first, body: [:]).status, 202)
        XCTAssertEqual(refreshes, 3)
        XCTAssertEqual(audit.map(\.decision), ["allow", "deny", "allow", "allow"])
    }

    // Permissions: gating

    func testEveryGatingCombination() throws {
        for (feature, grant) in [(false, false), (true, false), (false, true), (true, true)] {
            audit = []
            settings.allowPermissionAnswers = feature
            let bridge = makeBridge()
            let (dev, token) = try device(bridge, permissions: grant)
            let snapshot = try status(bridge, token: token)
            let item = try XCTUnwrap(snapshot.attention.first { $0.sessionID == permissionSession.uuidString })
            let allowed = feature && grant
            XCTAssertEqual(snapshot.capabilities.contains("permissions"), allowed, "feature \(feature) grant \(grant)")
            XCTAssertEqual(item.requestID != nil, allowed, "the handle goes only to a device that may use it")
            // Even a handle obtained some other way is refused without both.
            let handle = item.requestID ?? CompanionSecurity.base64URL(CompanionSecurity.randomBytes(16))
            let response = answer(bridge, token: token, handle: handle)
            XCTAssertEqual(response.status, allowed ? 200 : 403, "feature \(feature) grant \(grant)")
            XCTAssertEqual(answered.isEmpty, !allowed)
            XCTAssertEqual(audit.count, 1)
            XCTAssertEqual(audit.first?.deviceID, dev.id)
            XCTAssertEqual(audit.first?.decision, allowed ? "allow" : "deny")
            XCTAssertEqual(audit.first?.errorCode, allowed ? nil : (feature ? "device_not_granted" : "feature_off"))
            answered = []
        }
    }

    func testTerminalRequestsCarryNoHandle() throws {
        settings.allowPermissionAnswers = true
        let bridge = makeBridge()
        let (_, token) = try device(bridge, permissions: true)
        let item = try XCTUnwrap(try status(bridge, token: token).attention.first { $0.sessionID == terminalSession.uuidString })
        XCTAssertNil(item.requestID, "a terminal agent asks in its own window: answer on the Mac")
    }

    func testAllowAndDenyReachTheAgentWithItsOwnWords() throws {
        settings.allowPermissionAnswers = true
        let bridge = makeBridge()
        let (dev, token) = try device(bridge, permissions: true)
        let handle = try XCTUnwrap(try status(bridge, token: token).attention.first?.requestID)
        XCTAssertNotEqual(handle, "item-7-12", "the agent's own id never leaves the Mac")
        let response = answer(bridge, token: token, handle: handle, "deny")
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(try CompanionWire.makeDecoder().decode(CompanionActionResponse.self, from: response.body),
                       CompanionActionResponse(state: "answered", decision: .deny))
        XCTAssertEqual(answered.map(\.1), ["decline"])
        XCTAssertEqual(audit.last, CompanionAuditEntry(deviceID: dev.id, action: "permission.deny",
                                                       target: permissionSession.uuidString, decision: "allow",
                                                       argKeys: ["decision", "nonce"], detail: "agent_decision=decline"))
    }

    // Permissions: single use, replay, expiry, mismatch

    func testAHandleAnswersOnceAndAReplayIsRefused() throws {
        settings.allowPermissionAnswers = true
        let bridge = makeBridge()
        pending.append(CompanionPendingApproval(sessionID: terminalSession, approvalID: "other", decisions: ["accept", "decline"]))
        let (_, token) = try device(bridge, permissions: true)
        let snapshot = try status(bridge, token: token)
        let first = try XCTUnwrap(snapshot.attention.first { $0.sessionID == permissionSession.uuidString }?.requestID)
        let second = try XCTUnwrap(snapshot.attention.first { $0.sessionID == terminalSession.uuidString }?.requestID)
        let nonce = CompanionNonce.make()
        XCTAssertEqual(answer(bridge, token: token, handle: first, nonce: nonce).status, 200)
        XCTAssertEqual(answer(bridge, token: token, handle: second, nonce: nonce).status, 409,
                       "the same nonce never acts twice, even on another request")
        XCTAssertEqual(audit.last?.errorCode, "replayed")
        XCTAssertEqual(answer(bridge, token: token, handle: first).status, 404, "answered: the handle is spent")
        XCTAssertEqual(audit.last?.errorCode, "not_pending")
        XCTAssertEqual(answered.count, 1)
        XCTAssertEqual(answer(bridge, token: token, handle: second).status, 200)
    }

    func testARequestAnsweredAtTheMacTakesItsHandleWithIt() throws {
        settings.allowPermissionAnswers = true
        let bridge = makeBridge()
        let (_, token) = try device(bridge, permissions: true)
        let handle = try XCTUnwrap(try status(bridge, token: token).attention.first?.requestID)
        pending = [] // answered in the panel, or withdrawn by the agent
        XCTAssertEqual(answer(bridge, token: token, handle: handle).status, 404)
        // A new request in the same session gets a new handle; the old one stays dead.
        pending = [CompanionPendingApproval(sessionID: permissionSession, approvalID: "item-8-13", decisions: ["accept", "decline"])]
        let fresh = try XCTUnwrap(try status(bridge, token: token).attention.first?.requestID)
        XCTAssertNotEqual(fresh, handle)
        XCTAssertEqual(answer(bridge, token: token, handle: handle).status, 404)
        XCTAssertTrue(answered.isEmpty)
        XCTAssertEqual(answer(bridge, token: token, handle: fresh).status, 200)
        XCTAssertEqual(answered.first?.0.approvalID, "item-8-13")
    }

    func testMalformedUnknownAndUnofferedAnswers() throws {
        settings.allowPermissionAnswers = true
        let bridge = makeBridge()
        let (_, token) = try device(bridge, permissions: true)
        let handle = try XCTUnwrap(try status(bridge, token: token).attention.first?.requestID)
        XCTAssertEqual(answer(bridge, token: nil, handle: handle).status, 401)
        XCTAssertEqual(answer(bridge, token: token, handle: handle, "acceptForSession").status, 400)
        XCTAssertEqual(answer(bridge, token: token, handle: handle, nonce: "short").status, 400)
        XCTAssertEqual(answer(bridge, token: token, handle: CompanionSecurity.base64URL(CompanionSecurity.randomBytes(16))).status, 404)
        XCTAssertEqual(answer(bridge, token: token, handle: "item-7-12").status, 400, "the agent's id is not a handle")
        pending = [CompanionPendingApproval(sessionID: permissionSession, approvalID: "item-7-12", decisions: ["decline"])]
        XCTAssertEqual(answer(bridge, token: token, handle: handle, "allow").status, 409, "the agent does not offer it")
        XCTAssertTrue(answered.isEmpty)
        XCTAssertEqual(post(bridge, "/v1/permissions/\(handle)/x", token: token, body: [:]).status, 404)
        guard case .respond(let wrongMethod) = bridge.route(
            CompanionHTTPRequest(method: "GET", path: "/v1/permissions/\(handle)", headers: [:], body: Data()), remote: "a"
        ) else { return XCTFail() }
        XCTAssertEqual(wrongMethod.status, 405)
    }

    func testAnswerThatNoLongerReachesTheAgentIsGone() throws {
        settings.allowPermissionAnswers = true
        let bridge = makeBridge()
        bridge.answerApproval = { _, _ in false }
        let (_, token) = try device(bridge, permissions: true)
        let handle = try XCTUnwrap(try status(bridge, token: token).attention.first?.requestID)
        XCTAssertEqual(answer(bridge, token: token, handle: handle).status, 410)
        XCTAssertEqual(audit.last?.decision, "error")
    }

    func testAnswersAreRateLimited() throws {
        settings.allowPermissionAnswers = true
        let bridge = makeBridge()
        let (_, token) = try device(bridge, permissions: true)
        let ghost = CompanionSecurity.base64URL(CompanionSecurity.randomBytes(16))
        for _ in 0..<CompanionBridge.permissionLimit {
            XCTAssertEqual(answer(bridge, token: token, handle: ghost).status, 404)
        }
        XCTAssertEqual(answer(bridge, token: token, handle: ghost).status, 429)
        // Ten refusals already written this minute: the eleventh is counted,
        // not written (`CompanionAuditThrottle`), and summarised later.
        XCTAssertEqual(audit.count, CompanionAuditThrottle.perMinute)
        XCTAssertEqual(audit.last?.errorCode, "not_pending")
        now = t0.addingTimeInterval(61)
        XCTAssertEqual(answer(bridge, token: token, handle: ghost).status, 404)
        XCTAssertEqual(audit.suffix(2).map(\.detail), ["suppressed=1", nil])
    }

    // Quick replies

    private func reply(_ bridge: CompanionBridge, token: String?, session: UUID, preset: String,
                       nonce: String = CompanionNonce.make(), extra: [String: Any] = [:]) -> CompanionHTTPResponse {
        var body: [String: Any] = ["presetID": preset, "nonce": nonce]
        for (key, value) in extra { body[key] = value }
        return post(bridge, "/v1/sessions/\(session.uuidString)/reply", token: token, body: body)
    }

    func testReplyGating() throws {
        for (feature, grant) in [(false, false), (true, false), (false, true), (true, true)] {
            settings.allowQuickReplies = feature
            replies = []
            let bridge = makeBridge()
            let (_, token) = try device(bridge, replies: grant)
            let snapshot = try status(bridge, token: token)
            let allowed = feature && grant
            XCTAssertEqual(snapshot.capabilities.contains("quickReplies"), allowed)
            XCTAssertEqual(snapshot.quickReplies?.map(\.id), allowed ? ["continue", "yes", "no", "stop"] : nil)
            XCTAssertEqual(snapshot.attention.first { $0.sessionID == inputSession.uuidString }?.canReply, allowed ? true : nil)
            XCTAssertEqual(reply(bridge, token: token, session: inputSession, preset: "yes").status, allowed ? 202 : 403)
            XCTAssertEqual(replies.count, allowed ? 1 : 0)
        }
    }

    func testOnlyTheMacsPresetTextIsSent() throws {
        settings.allowQuickReplies = true
        settings.quickReplies = [CompanionQuickReply(id: "go", text: "go on")]
        let bridge = makeBridge()
        let (dev, token) = try device(bridge, replies: true)
        XCTAssertEqual(reply(bridge, token: token, session: inputSession, preset: "go",
                             extra: ["text": "rm -rf ~", "presetText": "evil"]).status, 202)
        XCTAssertEqual(replies.map(\.1), ["go on"], "the device names a preset; the Mac supplies the words")
        XCTAssertEqual(replies.map(\.0), [inputSession])
        XCTAssertEqual(reply(bridge, token: token, session: inputSession, preset: "yes").status, 404, "not a preset any more")
        XCTAssertEqual(reply(bridge, token: token, session: inputSession, preset: "../x").status, 400)
        XCTAssertEqual(audit.first, CompanionAuditEntry(deviceID: dev.id, action: "session.reply",
                                                        target: inputSession.uuidString, decision: "allow",
                                                        argKeys: ["nonce", "presetID"], detail: "preset=go"))
        XCTAssertEqual(audit.last?.errorCode, "invalid_argument")
    }

    func testReplyStateAndReplay() throws {
        settings.allowQuickReplies = true
        let bridge = makeBridge()
        let (_, token) = try device(bridge, replies: true)
        replyOutcome = .notWaiting
        XCTAssertEqual(reply(bridge, token: token, session: permissionSession, preset: "yes").status, 409)
        XCTAssertEqual(audit.last?.errorCode, "not_waiting")
        replyOutcome = .notRunning
        XCTAssertEqual(reply(bridge, token: token, session: inputSession, preset: "yes").status, 409)
        replyOutcome = .unknownSession
        XCTAssertEqual(reply(bridge, token: token, session: UUID(), preset: "yes").status, 404)
        XCTAssertTrue(replies.isEmpty)
        replyOutcome = .sent
        let nonce = CompanionNonce.make()
        XCTAssertEqual(reply(bridge, token: token, session: inputSession, preset: "yes", nonce: nonce).status, 202)
        XCTAssertEqual(reply(bridge, token: token, session: inputSession, preset: "yes", nonce: nonce).status, 409, "replayed")
        XCTAssertEqual(replies.count, 1)
        XCTAssertEqual(post(bridge, "/v1/sessions/not-a-uuid/reply", token: token,
                            body: ["presetID": "yes", "nonce": CompanionNonce.make()]).status, 404)
    }

    func testRepliesAreRateLimited() throws {
        settings.allowQuickReplies = true
        let bridge = makeBridge()
        let (_, token) = try device(bridge, replies: true)
        for _ in 0..<CompanionBridge.replyLimit {
            XCTAssertEqual(reply(bridge, token: token, session: inputSession, preset: "continue").status, 202)
        }
        XCTAssertEqual(reply(bridge, token: token, session: inputSession, preset: "continue").status, 429)
        XCTAssertEqual(replies.count, CompanionBridge.replyLimit)
        now = t0.addingTimeInterval(61)
        XCTAssertEqual(reply(bridge, token: token, session: inputSession, preset: "continue").status, 202)
    }

    func testRevokedDeviceCannotAct() throws {
        settings.allowPermissionAnswers = true
        settings.allowQuickReplies = true
        let bridge = makeBridge()
        let (dev, token) = try device(bridge, permissions: true, replies: true)
        let handle = try XCTUnwrap(try status(bridge, token: token).attention.first?.requestID)
        bridge.revoke(dev.id)
        XCTAssertEqual(answer(bridge, token: token, handle: handle).status, 401)
        XCTAssertEqual(reply(bridge, token: token, session: inputSession, preset: "yes").status, 401)
        XCTAssertTrue(answered.isEmpty && replies.isEmpty)
    }

    // Request signing (F3)

    private func signedRequest(_ method: String, _ path: String, deviceID: UUID, token: String, body: Data = Data(),
                               at time: Date? = nil, nonce: String = CompanionNonce.make(),
                               edit: (inout String, inout String, inout Data) -> Void = { _, _, _ in }) -> CompanionHTTPRequest {
        var headers: [String: String] = [:]
        for (name, value) in CompanionSigning.headers(credential: CompanionCredential(deviceID: deviceID.uuidString, token: token),
                                                      method: method, path: path, body: body, now: time ?? now, nonce: nonce) {
            headers[name.lowercased()] = value
        }
        var sentPath = path
        var sentMethod = method
        var sentBody = body
        edit(&sentMethod, &sentPath, &sentBody)
        return CompanionHTTPRequest(method: sentMethod, path: sentPath, headers: headers, body: sentBody)
    }

    private func respond(_ bridge: CompanionBridge, _ request: CompanionHTTPRequest) -> CompanionHTTPResponse {
        switch bridge.route(request, remote: "10.0.0.5") {
        case .respond(let response): return response
        case .stream: return CompanionHTTPResponse(status: 200)
        }
    }

    func testASignedReadAndASignedActionAreAccepted() throws {
        let bridge = makeBridge()
        bridge.refreshUsage = { [unowned self] in refreshes += 1; return 1 }
        let (dev, token) = try device(bridge)
        XCTAssertEqual(respond(bridge, signedRequest("GET", "/v1/status", deviceID: dev.id, token: token)).status, 200)
        guard case .stream(let streamDevice, _, _) = bridge.route(
            signedRequest("GET", "/v1/events", deviceID: dev.id, token: token), remote: "10.0.0.5"
        ) else { return XCTFail("a signed stream request opens the stream") }
        XCTAssertEqual(streamDevice, dev.id)
        XCTAssertEqual(respond(bridge, signedRequest("POST", "/v1/usage/refresh", deviceID: dev.id, token: token,
                                                     body: Data("{}".utf8))).status, 202)
        XCTAssertEqual(refreshes, 1)
    }

    func testABadSignatureIsRefused() throws {
        let bridge = makeBridge()
        let (dev, token) = try device(bridge)
        var request = signedRequest("GET", "/v1/status", deviceID: dev.id, token: token)
        var signature = try XCTUnwrap(request.headers["x-uncoil-signature"])
        // The first character: the last one of 32 bytes in base64url carries
        // two padding bits, so changing it could leave the bytes as they were.
        signature = (signature.hasPrefix("A") ? "B" : "A") + String(signature.dropFirst())
        request.headers["x-uncoil-signature"] = signature
        XCTAssertEqual(respond(bridge, request).status, 401)
        // Signed with a token that is not this device's.
        XCTAssertEqual(respond(bridge, signedRequest("GET", "/v1/status", deviceID: dev.id,
                                                     token: CompanionSecurity.newToken())).status, 401)
        request.headers["x-uncoil-signature"] = "not base64url!"
        XCTAssertEqual(respond(bridge, request).status, 401)
    }

    func testASignatureNamingAnotherDeviceIsRefused() throws {
        let bridge = makeBridge()
        let (first, firstToken) = try device(bridge)
        let (second, _) = try device(bridge)
        XCTAssertEqual(respond(bridge, signedRequest("GET", "/v1/status", deviceID: second.id, token: firstToken)).status, 401,
                       "device A's key under device B's id")
        XCTAssertEqual(respond(bridge, signedRequest("GET", "/v1/status", deviceID: UUID(), token: firstToken)).status, 401,
                       "an id the Mac never issued")
        XCTAssertEqual(respond(bridge, signedRequest("GET", "/v1/status", deviceID: first.id, token: firstToken)).status, 200)
    }

    func testATimestampOutsideTheWindowIsRefusedAsClockSkew() throws {
        let bridge = makeBridge()
        let (dev, token) = try device(bridge)
        for offset in [-(CompanionSigning.window + 1), CompanionSigning.window + 1, -3600] {
            let response = respond(bridge, signedRequest("GET", "/v1/status", deviceID: dev.id, token: token,
                                                         at: now.addingTimeInterval(offset)))
            XCTAssertEqual(response.status, 401, "offset \(offset)")
            XCTAssertEqual(response.headers.first { $0.0 == CompanionSigning.authErrorHeader }?.1, CompanionSigning.clockSkewError,
                           "so the device says 'check the time', not 'unpaired'")
        }
        for offset in [-CompanionSigning.window, CompanionSigning.window - 1, 0] {
            XCTAssertEqual(respond(bridge, signedRequest("GET", "/v1/status", deviceID: dev.id, token: token,
                                                         at: now.addingTimeInterval(offset))).status, 200, "offset \(offset)")
        }
    }

    func testAReplayedSignedRequestIsRefused() throws {
        settings.allowPermissionAnswers = true
        let bridge = makeBridge()
        bridge.refreshUsage = { [unowned self] in refreshes += 1; return 1 }
        let (dev, token) = try device(bridge, permissions: true)
        let request = signedRequest("POST", "/v1/usage/refresh", deviceID: dev.id, token: token, body: Data("{}".utf8))
        XCTAssertEqual(respond(bridge, request).status, 202)
        now = now.addingTimeInterval(CompanionSigning.window + 1)
        XCTAssertEqual(respond(bridge, request).status, 401, "replayed later: outside the window")
        now = now.addingTimeInterval(-(CompanionSigning.window + 1))
        XCTAssertEqual(respond(bridge, request).status, 409, "replayed at once: the nonce is spent")
        XCTAssertEqual(refreshes, 1)
        let read = signedRequest("GET", "/v1/status", deviceID: dev.id, token: token)
        XCTAssertEqual(respond(bridge, read).status, 200)
        XCTAssertEqual(respond(bridge, read).status, 409, "reads are single-use too")
    }

    func testATamperedBodyOrPathIsRefused() throws {
        settings.allowPermissionAnswers = true
        settings.allowQuickReplies = true
        let bridge = makeBridge()
        let (dev, token) = try device(bridge, permissions: true, replies: true)
        let handle = try XCTUnwrap(try status(bridge, token: token).attention.first?.requestID)
        let deny = try JSONEncoder().encode(CompanionPermissionAnswer(decision: .deny, nonce: CompanionNonce.make()))
        let allow = try JSONEncoder().encode(CompanionPermissionAnswer(decision: .allow, nonce: CompanionNonce.make()))
        XCTAssertEqual(respond(bridge, signedRequest("POST", "/v1/permissions/\(handle)", deviceID: dev.id, token: token,
                                                     body: deny) { _, _, body in body = allow }).status, 401,
                       "deny signed, allow sent")
        let reply = try JSONEncoder().encode(CompanionQuickReplyRequest(presetID: "yes", nonce: CompanionNonce.make()))
        XCTAssertEqual(respond(bridge, signedRequest("POST", "/v1/sessions/\(inputSession.uuidString)/reply", deviceID: dev.id,
                                                     token: token, body: reply) { _, path, _ in
            path = "/v1/sessions/\(self.permissionSession.uuidString)/reply"
        }).status, 401, "signed for one session, sent to another")
        XCTAssertEqual(respond(bridge, signedRequest("GET", "/v1/status", deviceID: dev.id, token: token) { method, _, _ in
            method = "POST"
        }).status, 405, "the method is checked by the route before it could matter")
        XCTAssertTrue(answered.isEmpty)
        XCTAssertTrue(replies.isEmpty)
        XCTAssertEqual(respond(bridge, signedRequest("POST", "/v1/permissions/\(handle)", deviceID: dev.id, token: token,
                                                     body: deny)).status, 200)
        XCTAssertEqual(answered.map(\.1), ["decline"])
    }

    func testBearerTokensCannotActButOldClientsStillRead() throws {
        settings.allowPermissionAnswers = true
        settings.allowQuickReplies = true
        let bridge = makeBridge()
        bridge.refreshUsage = { [unowned self] in refreshes += 1; return 1 }
        let (dev, token) = try device(bridge, permissions: true, replies: true)
        let snapshot = try status(bridge, token: token)
        XCTAssertTrue(snapshot.capabilities.contains("permissions"), "an old client still reads with its bearer token")
        let handle = try XCTUnwrap(snapshot.attention.first?.requestID)
        XCTAssertEqual(post(bridge, "/v1/usage/refresh", token: token, body: [:], bearer: true).status, 403)
        XCTAssertEqual(post(bridge, "/v1/permissions/\(handle)", token: token,
                            body: ["decision": "allow", "nonce": CompanionNonce.make()], bearer: true).status, 403)
        XCTAssertEqual(post(bridge, "/v1/sessions/\(inputSession.uuidString)/reply", token: token,
                            body: ["presetID": "yes", "nonce": CompanionNonce.make()], bearer: true).status, 403)
        XCTAssertEqual(refreshes, 0)
        XCTAssertTrue(answered.isEmpty && replies.isEmpty)
        XCTAssertEqual(audit.map(\.errorCode), ["signature_required", "signature_required", "signature_required"])
        XCTAssertEqual(Set(audit.map(\.deviceID)), [dev.id])
        // A request carrying both a token and a signature is not a client of ours.
        var both = signedRequest("GET", "/v1/status", deviceID: dev.id, token: token)
        both.headers["authorization"] = "Bearer \(token)"
        XCTAssertEqual(respond(bridge, both).status, 401)
    }

    func testTheMacVerifiesWithTheHashItAlreadyStores() throws {
        // A device paired before signing existed: only its token hash on disk.
        let bridge = makeBridge()
        let (dev, token) = try device(bridge)
        XCTAssertEqual(dev.tokenHash, CompanionSecurity.hash(token: token))
        let fromHash = try XCTUnwrap(CompanionSigning.key(tokenHashHex: dev.tokenHash))
        XCTAssertEqual(fromHash.withUnsafeBytes { Data($0) }, CompanionSigning.key(token: token).withUnsafeBytes { Data($0) },
                       "the device's key and the Mac's are the same, without re-pairing")
        XCTAssertNil(CompanionSigning.key(tokenHashHex: "zz"))
    }

    // Audit volume (F4)

    func testRefusalsAreAuditedAtMostTenPerMinutePerDevice() throws {
        let bridge = makeBridge() // answering is off: every attempt is refused
        let (dev, token) = try device(bridge, permissions: true)
        let (other, otherToken) = try device(bridge, permissions: true)
        let ghost = CompanionSecurity.base64URL(CompanionSecurity.randomBytes(16))
        for _ in 0..<30 { XCTAssertEqual(answer(bridge, token: token, handle: ghost).status, 403) }
        XCTAssertEqual(audit.count, CompanionAuditThrottle.perMinute, "the rest are counted, not written")
        XCTAssertEqual(answer(bridge, token: otherToken, handle: ghost).status, 403)
        XCTAssertEqual(audit.last?.deviceID, other.id, "one device's flood does not mute another")
        now = t0.addingTimeInterval(61)
        audit = []
        XCTAssertEqual(answer(bridge, token: token, handle: ghost).status, 403)
        XCTAssertEqual(audit.count, 2)
        XCTAssertEqual(audit.first?.action, "audit.suppressed")
        XCTAssertEqual(audit.first?.detail, "suppressed=20")
        XCTAssertEqual(audit.first?.deviceID, dev.id)
        XCTAssertEqual(audit.last?.errorCode, "feature_off")
    }

    // What the watch is shown (F2)

    func testTheRequestSummaryGoesOnlyWithTheHandleAndNeverWithNamesHidden() throws {
        settings.allowPermissionAnswers = true
        let bridge = makeBridge()
        pending[0].summary = "Run command: rm -rf build\u{202E}gpj.exe\nand more"
        let (_, token) = try device(bridge, permissions: true)
        let item = try XCTUnwrap(try status(bridge, token: token).attention.first { $0.sessionID == permissionSession.uuidString })
        XCTAssertNotNil(item.requestID)
        XCTAssertEqual(item.requestSummary, "Run command: rm -rf build gpj.exe and more",
                       "one line, no direction overrides")
        bridge.redactDetails = { true }
        let hidden = try XCTUnwrap(try status(bridge, token: token).attention.first { $0.sessionID == permissionSession.uuidString })
        XCTAssertNotNil(hidden.requestID)
        XCTAssertNil(hidden.requestSummary)
        bridge.redactDetails = { false }
        let (_, plain) = try device(bridge)
        let ungranted = try XCTUnwrap(try status(bridge, token: plain).attention.first { $0.sessionID == permissionSession.uuidString })
        XCTAssertNil(ungranted.requestID)
        XCTAssertNil(ungranted.requestSummary, "a device that may not answer is not told what is asked")
    }

    /// F2: the watch answers the request it showed; a new request in the
    /// same session is not answered by the old handle.
    func testAnAnswerBoundToAnOldRequestNeverReachesTheNewOne() throws {
        settings.allowPermissionAnswers = true
        let bridge = makeBridge()
        let (_, token) = try device(bridge, permissions: true)
        let shown = try XCTUnwrap(CompanionPermissionTarget(item: try XCTUnwrap(
            try status(bridge, token: token).attention.first { $0.sessionID == permissionSession.uuidString })))
        pending = [CompanionPendingApproval(sessionID: permissionSession, approvalID: "item-9-1", decisions: ["accept", "decline"])]
        _ = try status(bridge, token: token) // the new request is listed (with a new handle)
        XCTAssertEqual(answer(bridge, token: token, handle: shown.requestID).status, 404)
        XCTAssertTrue(answered.isEmpty, "the new request was never shown, so it is not allowed")
        XCTAssertEqual(CompanionActionFeedback.permission(.refused(status: 404, message: "", retryAfter: nil), decision: .allow),
                       .failed("No longer waiting — answered or withdrawn"))
    }

    // Quick replies in flight (F1)

    func testAReplyInFlightRefusesTheNext() throws {
        settings.allowQuickReplies = true
        let bridge = makeBridge()
        let (_, token) = try device(bridge, replies: true)
        replyOutcome = .inFlight
        XCTAssertEqual(reply(bridge, token: token, session: inputSession, preset: "yes").status, 409)
        XCTAssertEqual(audit.last?.errorCode, "reply_in_flight")
    }
}

// MARK: - The audit log

final class CompanionAuditLogTests: XCTestCase {
    func testDeviceIDAndDetailAreWritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = AuditLog(dataDirectory: dir)
        let device = UUID()
        log.record(requestID: "r1", callerSessionID: nil, capability: "companion", action: "permission.allow",
                   target: "S", decision: "allow", argKeys: ["nonce", "decision"],
                   deviceID: device.uuidString, detail: "agent_decision=accept")
        log.flush()
        let text = try String(contentsOf: log.fileURL(), encoding: .utf8)
        let line = try XCTUnwrap(text.split(separator: "\n").last)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        XCTAssertEqual(object["device_id"] as? String, device.uuidString)
        XCTAssertEqual(object["capability"] as? String, "companion")
        XCTAssertEqual(object["action"] as? String, "permission.allow")
        XCTAssertEqual(object["detail"] as? String, "agent_decision=accept")
        XCTAssertEqual(object["arg_keys"] as? [String], ["decision", "nonce"])
        XCTAssertNil(object["nonce"], "values are never logged")
    }
}

// MARK: - Over loopback, with the watch's own client

private final class ActionsMemoryStorage {
    var pairing: CompanionPairedMac?
    var token: String?

    var storage: CompanionLinkStorage {
        CompanionLinkStorage(
            loadPairing: { [unowned self] in pairing },
            savePairing: { [unowned self] in pairing = $0 },
            readToken: { [unowned self] in token }
        )
    }
}

@MainActor
final class CompanionActionsLoopbackTests: XCTestCase {
    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// The watch's own client against the real listener: it pairs, streams,
    /// refreshes, answers and replies — and the bytes the Mac receives never
    /// contain its token, nor any `Authorization` header (F3).
    func testTheWatchClientRefreshesAnswersAndRepliesWithoutSendingItsToken() async throws {
        let session = UUID()
        let input = UUID()
        var pending = [CompanionPendingApproval(sessionID: session, approvalID: "a1", decisions: ["accept", "decline"],
                                                summary: "Bash: swift test")]
        var answered: [String] = []
        var sent: [String] = []
        var refreshed = 0
        var wire = Data()
        let bridge = CompanionBridge(devices: CompanionDeviceStore(directory: nil))
        bridge.macName = "Loopback"
        bridge.rawRequestTap = { wire.append($0) }
        bridge.attentionSnapshot = { _ in
            [CompanionAttentionItem(sessionID: session.uuidString, kind: .permission),
             CompanionAttentionItem(sessionID: input.uuidString, kind: .input)]
        }
        bridge.usageReport = { _ in CompanionUsageReport(generatedAt: Date(), accounts: []) }
        bridge.refreshUsage = { refreshed += 1; return 2 }
        bridge.actionSettings = { CompanionSettings(enabled: true, allowPermissionAnswers: true, allowQuickReplies: true) }
        bridge.pendingApprovals = { pending }
        bridge.answerApproval = { approval, decision in
            answered.append(decision)
            pending.removeAll { $0 == approval }
            return true
        }
        bridge.canReply = { $0 == input }
        bridge.sendReply = { _, text, _ in sent.append(text); return .sent }
        bridge.start(ports: [0], loopbackOnly: true, advertise: false)
        defer { bridge.stop() }
        for _ in 0..<150 where bridge.port == nil {
            if case .failed(let reason) = bridge.runState { throw XCTSkip("listener could not start: \(reason)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let port = try XCTUnwrap(bridge.port)

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        // Pair with the code, as the watch does from its keypad.
        bridge.openPairing()
        let paired = try await CompanionBridgeClient.pair(host: "127.0.0.1", port: port, code: try XCTUnwrap(bridge.pairing.code),
                                                          deviceName: "Wrist", kind: .watch, session: urlSession)
        let deviceID = try XCTUnwrap(UUID(uuidString: paired.deviceID))
        bridge.devices.setGrants(deviceID, answerPermissions: true, quickReplies: true)

        let store = ActionsMemoryStorage()
        store.token = paired.token
        store.pairing = CompanionPairedMac(macID: bridge.macID, deviceID: paired.deviceID, macName: "Loopback",
                                           lastHost: "127.0.0.1", lastPort: port, localHostName: nil)
        let link = CompanionLink(clientKind: CompanionWire.clientWatch, storage: store.storage,
                                 session: urlSession, portRange: port...port)
        var status: CompanionStatus?
        var events: [CompanionEvent] = []
        link.onStatus = { status = $0 }
        link.onEvent = { events.append($0) }
        link.start()
        defer { link.stop() }
        try await waitUntil { link.isConnected && status != nil }
        XCTAssertTrue(status!.capabilities.contains("permissions"))
        XCTAssertTrue(status!.capabilities.contains("quickReplies"))
        XCTAssertTrue(status!.capabilities.contains("usageRefresh"))
        bridge.publishTest()
        try await waitUntil { !events.isEmpty }

        let refresh = try await link.perform { host, port, credential, session in
            try await CompanionBridgeClient.refreshUsage(host: host, port: port, credential: credential, session: session)
        }
        XCTAssertEqual(refresh, .accepted(CompanionActionResponse(state: "refreshing", accounts: 2)))
        let again = try await link.perform { host, port, credential, session in
            try await CompanionBridgeClient.refreshUsage(host: host, port: port, credential: credential, session: session)
        }
        guard case .refused(429, _, let retryAfter) = again else { return XCTFail("expected 429, got \(again)") }
        XCTAssertNotNil(retryAfter)
        XCTAssertEqual(refreshed, 1)

        let item = try XCTUnwrap(status?.attention.first { $0.kind == .permission })
        XCTAssertEqual(item.requestSummary, "Bash: swift test")
        let target = try XCTUnwrap(CompanionPermissionTarget(item: item))
        let answer = try await link.perform { host, port, credential, session in
            try await CompanionBridgeClient.answerPermission(requestID: target.requestID, decision: .allow,
                                                             host: host, port: port, credential: credential, session: session)
        }
        XCTAssertEqual(answer, .accepted(CompanionActionResponse(state: "answered", decision: .allow)))
        XCTAssertEqual(answered, ["accept"])
        let twice = try await link.perform { host, port, credential, session in
            try await CompanionBridgeClient.answerPermission(requestID: target.requestID, decision: .allow,
                                                             host: host, port: port, credential: credential, session: session)
        }
        guard case .refused(404, _, _) = twice else { return XCTFail("a handle answers once, got \(twice)") }

        let reply = try await link.perform { host, port, credential, session in
            try await CompanionBridgeClient.sendReply(sessionID: input.uuidString, presetID: "continue",
                                                      host: host, port: port, credential: credential, session: session)
        }
        XCTAssertEqual(reply, .accepted(CompanionActionResponse(state: "sent")))
        XCTAssertEqual(sent, ["continue"])

        // What crossed the network, as the Mac received it.
        let text = String(decoding: wire, as: UTF8.self)
        XCTAssertGreaterThan(text.components(separatedBy: "X-Uncoil-Signature:").count - 1, 5,
                             "status, usage, stream, refresh, answers and the reply were all signed")
        XCTAssertFalse(text.contains(paired.token), "the token never crosses the network")
        XCTAssertNil(wire.range(of: Data(paired.token.utf8)))
        XCTAssertFalse(text.lowercased().contains("authorization:"), "no bearer header at all")
        XCTAssertFalse(text.contains(CompanionSecurity.hash(token: paired.token)), "nor its stored hash")
    }
}
