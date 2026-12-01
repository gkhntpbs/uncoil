import CryptoKit
import XCTest
@testable import Uncoil

// The companion's second line of defence: request signing, replies that
// re-check the session before every keystroke that matters, answers bound to
// the request that was shown, and a bounded audit log. The route-level checks
// live with the routes in CompanionActionsTests.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

// MARK: - Request signing

final class CompanionSigningTests: XCTestCase {
    private let credential = CompanionCredential(deviceID: UUID().uuidString, token: CompanionSecurity.newToken())

    func testTheCanonicalStringCoversMethodPathTimeNonceAndBody() {
        let body = Data(#"{"decision":"deny"}"#.utf8)
        let canonical = String(decoding: CompanionSigning.canonical(method: "POST", path: "/v1/permissions/abc",
                                                                    timestamp: "1800000000", nonce: "n", body: body), as: UTF8.self)
        XCTAssertEqual(canonical, "POST\n/v1/permissions/abc\n1800000000\nn\n" + CompanionSigning.bodyHash(body))
        XCTAssertEqual(CompanionSigning.bodyHash(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testEveryPartChangesTheSignature() {
        let key = CompanionSigning.key(token: credential.token)
        func sign(_ method: String = "POST", _ path: String = "/v1/usage/refresh", _ ts: String = "1",
                  _ nonce: String = "n", _ body: String = "{}") -> String {
            CompanionSigning.signature(key: key, method: method, path: path, timestamp: ts, nonce: nonce, body: Data(body.utf8))
        }
        let base = sign()
        XCTAssertEqual(base, sign(), "deterministic")
        XCTAssertNotEqual(base, sign("GET"))
        XCTAssertNotEqual(base, sign("POST", "/v1/usage"))
        XCTAssertNotEqual(base, sign("POST", "/v1/usage/refresh", "2"))
        XCTAssertNotEqual(base, sign("POST", "/v1/usage/refresh", "1", "m"))
        XCTAssertNotEqual(base, sign("POST", "/v1/usage/refresh", "1", "n", "{ }"))
        XCTAssertEqual(CompanionSigning.decodeBase64URL(base)?.count, 32)
    }

    func testHeadersCarryNoTokenAndTheTimeIsTheDevicesOwn() {
        let headers = CompanionSigning.headers(credential: credential, method: "GET", path: "/v1/status",
                                               body: Data(), now: t0.addingTimeInterval(0.9))
        XCTAssertEqual(Set(headers.keys), [CompanionSigning.deviceHeader, CompanionSigning.timestampHeader,
                                           CompanionSigning.nonceHeader, CompanionSigning.signatureHeader])
        XCTAssertEqual(headers[CompanionSigning.timestampHeader], "1800000000")
        XCTAssertEqual(headers[CompanionSigning.deviceHeader], credential.deviceID)
        XCTAssertTrue(CompanionNonce.isValid(headers[CompanionSigning.nonceHeader]!))
        XCTAssertFalse(headers.values.contains { $0.contains(credential.token) })
        XCTAssertFalse(headers.values.contains(CompanionSecurity.hash(token: credential.token)))
    }

    func testTheClientSignsThePathItSends() throws {
        var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:7860/v1/sessions/ABC/reply")))
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("Bearer leftover", forHTTPHeaderField: "Authorization")
        CompanionBridgeClient.sign(&request, credential: credential, now: t0)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "a signed request never carries a token")
        let ts = try XCTUnwrap(request.value(forHTTPHeaderField: CompanionSigning.timestampHeader))
        let nonce = try XCTUnwrap(request.value(forHTTPHeaderField: CompanionSigning.nonceHeader))
        XCTAssertEqual(request.value(forHTTPHeaderField: CompanionSigning.signatureHeader),
                       CompanionSigning.signature(key: CompanionSigning.key(token: credential.token), method: "POST",
                                                  path: "/v1/sessions/ABC/reply", timestamp: ts, nonce: nonce, body: Data("{}".utf8)))
    }

    /// The comparison the Mac uses: length first, then every byte, no early
    /// exit on the first difference.
    func testConstantTimeCompare() {
        let a = Data(repeating: 7, count: 32)
        var b = a
        XCTAssertTrue(CompanionSecurity.constantTimeEqual(a, b))
        b[0] ^= 1
        XCTAssertFalse(CompanionSecurity.constantTimeEqual(a, b))
        b = a
        b[31] ^= 0x80
        XCTAssertFalse(CompanionSecurity.constantTimeEqual(a, b))
        XCTAssertFalse(CompanionSecurity.constantTimeEqual(a, a.prefix(31)))
        XCTAssertTrue(CompanionSecurity.constantTimeEqual(a.dropFirst(4), Data(repeating: 7, count: 28)),
                      "slices compare by content, not by index")
    }

    func testTheSignatureNonceLedger() {
        var ledger = CompanionSignatureNonceLedger()
        let device = UUID()
        XCTAssertEqual(ledger.use("n1", device: device, now: t0), .fresh)
        XCTAssertEqual(ledger.use("n1", device: device, now: t0.addingTimeInterval(200)), .replayed,
                       "kept for as long as the window could let it through")
        XCTAssertEqual(ledger.use("n1", device: UUID(), now: t0), .fresh, "per device")
        XCTAssertEqual(ledger.use("n1", device: device, now: t0.addingTimeInterval(CompanionSignatureNonceLedger.lifetime + 1)),
                       .fresh)
        var full = CompanionSignatureNonceLedger()
        for index in 0..<CompanionSignatureNonceLedger.capacityPerDevice {
            XCTAssertEqual(full.use("n\(index)", device: device, now: t0), .fresh)
        }
        XCTAssertEqual(full.use("one-more", device: device, now: t0), .full, "never forgets a live nonce to make room")
        XCTAssertEqual(full.use("n0", device: device, now: t0), .replayed)
        XCTAssertEqual(full.use("one-more", device: UUID(), now: t0), .fresh, "another device is unaffected")
    }
}

// MARK: - The audit throttle

final class CompanionAuditThrottleTests: XCTestCase {
    func testFirstTenThenCountedThenSummarised() {
        var throttle = CompanionAuditThrottle()
        let device = UUID()
        let entry = CompanionAuditEntry(deviceID: device, action: "permission.allow", target: nil, decision: "deny",
                                        errorCode: "feature_off")
        var written = 0
        for second in 0..<50 { written += throttle.admit(entry, now: t0.addingTimeInterval(Double(second))).count }
        XCTAssertEqual(written, CompanionAuditThrottle.perMinute)
        let next = throttle.admit(entry, now: t0.addingTimeInterval(61))
        XCTAssertEqual(next.map(\.action), ["audit.suppressed", "permission.allow"])
        XCTAssertEqual(next.first?.detail, "suppressed=40")
        XCTAssertEqual(throttle.admit(entry, now: t0.addingTimeInterval(62)).count, 1, "no summary twice")
    }
}

// MARK: - Answers bound to the request shown

final class CompanionPermissionTargetTests: XCTestCase {
    func testOnlyARequestThisWatchMayAnswerIsATarget() {
        XCTAssertNil(CompanionPermissionTarget(item: CompanionAttentionItem(sessionID: "s", kind: .permission)),
                     "no handle: answer on the Mac")
        XCTAssertNil(CompanionPermissionTarget(item: CompanionAttentionItem(sessionID: "s", kind: .input, requestID: "h")))
        let target = CompanionPermissionTarget(item: CompanionAttentionItem(sessionID: "s", kind: .permission,
                                                                            requestID: "h1", requestSummary: "Bash: ls"))
        XCTAssertEqual(target, CompanionPermissionTarget(sessionID: "s", requestID: "h1", summary: "Bash: ls"))
    }

    func testTheNotificationCarriesTheHandle() {
        let target = CompanionPermissionTarget(sessionID: "s", requestID: "h1", summary: "Bash: ls")
        let info: [AnyHashable: Any] = target.userInfo
        XCTAssertEqual(CompanionPermissionTarget(userInfo: info), target)
        XCTAssertNil(CompanionPermissionTarget(userInfo: ["sessionID": "s"]),
                     "a notification from before this version answers nothing")
    }

    func testTheConfirmationSaysWhatIsAllowed() {
        XCTAssertEqual(CompanionPermissionTarget(sessionID: "s", requestID: "h", summary: "Bash: rm -rf build")
            .confirmation(session: "uncoil · tests"), "uncoil · tests\nBash: rm -rf build\nThe agent goes ahead once.")
        XCTAssertEqual(CompanionPermissionTarget(sessionID: "s", requestID: "h").confirmation(session: "uncoil · tests"),
                       "uncoil · tests. The agent goes ahead once.")
    }

    func testTheSummaryIsSanitizedAndBounded() {
        XCTAssertEqual(CompanionApprovalSummary.make(title: "Run command", detail: "git push\u{1B}[2J --force"),
                       "Run command: git push [2J --force")
        XCTAssertEqual(CompanionApprovalSummary.make(title: "  ", detail: nil), nil)
        let long = CompanionApprovalSummary.make(title: "Edit", detail: String(repeating: "a", count: 300))
        XCTAssertEqual(long?.count, CompanionApprovalSummary.maxLength)
        XCTAssertTrue(long?.hasSuffix("…") == true)
        XCTAssertEqual(CompanionApprovalSummary.clean("a\u{200B}b\u{2066}c"), "a b c", "format characters never pass")
    }
}

// MARK: - Replies re-checked at every step

@MainActor
final class CompanionReplyCoordinatorTests: XCTestCase {
    private var outcome: CompanionReplyOutcome = .sent
    private var status: AgentSessionStatus = .waitingForInput
    private var log: [String] = []
    private var aborted: [(UUID, UUID, String)] = []
    private var now = t0
    /// Runs while the delivery waits for the terminal's input.
    private var duringWait: () -> Void = {}
    /// Runs between the text and Enter.
    private var duringSettle: () -> Void = {}

    private func makeCoordinator(known: Bool = true) -> CompanionReplyCoordinator {
        let coordinator = CompanionReplyCoordinator(
            eligibility: { [unowned self] _ in outcome },
            status: { [unowned self] _ in status },
            steps: { [unowned self] _, text in
                guard known else { return nil }
                return CompanionReplyDelivery.Steps(
                    waitUntilReady: { self.log.append("wait"); self.duringWait() },
                    typeText: { self.log.append("text:\(text)") },
                    settle: { self.log.append("settle"); self.duringSettle() },
                    pressEnter: { self.log.append("enter") }
                )
            }
        )
        coordinator.onAborted = { [unowned self] in aborted.append(($0, $1, $2)) }
        coordinator.clock = { [unowned self] in now }
        return coordinator
    }

    func testAnEligibleReplyIsTypedThenEntered() async {
        let coordinator = makeCoordinator()
        let session = UUID()
        XCTAssertEqual(coordinator.send(session, text: "continue", device: UUID()), .sent)
        let result = await coordinator.lastDelivery?.value
        XCTAssertEqual(result, .delivered)
        XCTAssertEqual(log, ["wait", "text:continue", "settle", "enter"])
        XCTAssertTrue(aborted.isEmpty)
    }

    /// The bug: eligibility was checked once, when the request arrived. A
    /// turn started at the Mac while the terminal's input was awaited went
    /// unnoticed and the reply was typed into whatever was on screen.
    func testAStateChangeWhileWaitingCallsTheDeliveryOff() async {
        let coordinator = makeCoordinator()
        let session = UUID()
        let device = UUID()
        duringWait = { [unowned self] in outcome = .notWaiting; status = .running }
        XCTAssertEqual(coordinator.send(session, text: "yes", device: device), .sent)
        let result = await coordinator.lastDelivery?.value
        XCTAssertEqual(result, .aborted(stage: "before_text"))
        XCTAssertEqual(log, ["wait"], "nothing typed")
        XCTAssertEqual(aborted.map(\.2), ["before_text"])
        XCTAssertEqual(aborted.first?.0, session)
        XCTAssertEqual(aborted.first?.1, device)
        XCTAssertFalse(coordinator.isInFlight(session), "an aborted delivery releases the session")
    }

    /// A permission prompt appearing between the text and Enter: Enter would
    /// pick the prompt's default answer. It is never pressed.
    func testAPermissionPromptBeforeEnterKeepsEnterUnpressed() async {
        let coordinator = makeCoordinator()
        duringSettle = { [unowned self] in outcome = .notWaiting; status = .waitingForPermission }
        XCTAssertEqual(coordinator.send(UUID(), text: "yes", device: UUID()), .sent)
        let result = await coordinator.lastDelivery?.value
        XCTAssertEqual(result, .aborted(stage: "before_enter"))
        XCTAssertEqual(log, ["wait", "text:yes", "settle"])
        XCTAssertFalse(log.contains("enter"))
        XCTAssertEqual(aborted.map(\.2), ["before_enter"])
    }

    /// The other half of the bug: a second reply arriving while the first is
    /// still being typed (the status stays "waiting for input" until the
    /// agent's prompt-submit hook fires) is refused.
    func testOneReplyPerSessionUntilTheSessionMovesOn() async {
        let coordinator = makeCoordinator()
        let session = UUID()
        let other = UUID()
        XCTAssertEqual(coordinator.send(session, text: "yes", device: UUID()), .sent)
        XCTAssertTrue(coordinator.isInFlight(session))
        XCTAssertFalse(coordinator.canReply(session), "/v1/status stops offering it")
        XCTAssertEqual(coordinator.send(session, text: "no", device: UUID()), .inFlight)
        XCTAssertEqual(coordinator.send(other, text: "no", device: UUID()), .sent, "per session")
        _ = await coordinator.lastDelivery?.value
        XCTAssertEqual(coordinator.send(session, text: "no", device: UUID()), .inFlight,
                       "delivered, but the session has not left waiting for input yet")
        status = .thinking
        coordinator.statusChanged(session)
        XCTAssertFalse(coordinator.isInFlight(session))
        status = .waitingForInput
        XCTAssertTrue(coordinator.canReply(session))
        XCTAssertEqual(log.filter { $0.hasPrefix("text:") }, ["text:yes", "text:no"])
    }

    func testALockNothingReleasedTimesOut() async {
        let coordinator = makeCoordinator()
        let session = UUID()
        XCTAssertEqual(coordinator.send(session, text: "yes", device: UUID()), .sent)
        _ = await coordinator.lastDelivery?.value
        now = t0.addingTimeInterval(CompanionReplyCoordinator.lockTimeout - 1)
        XCTAssertTrue(coordinator.isInFlight(session))
        now = t0.addingTimeInterval(CompanionReplyCoordinator.lockTimeout)
        XCTAssertFalse(coordinator.isInFlight(session))
    }

    func testIneligibleAndUnknownSessionsAreRefusedUpFront() {
        outcome = .notWaiting
        XCTAssertEqual(makeCoordinator().send(UUID(), text: "yes", device: UUID()), .notWaiting)
        outcome = .notRunning
        XCTAssertEqual(makeCoordinator().send(UUID(), text: "yes", device: UUID()), .notRunning)
        outcome = .sent
        XCTAssertEqual(makeCoordinator(known: false).send(UUID(), text: "yes", device: UUID()), .unknownSession)
        XCTAssertTrue(log.isEmpty)
    }
}

// MARK: - Evidence of a plain input prompt

final class ClaudeInputPromptEvidenceTests: XCTestCase {
    func testOnlyTheIdlePromptCounts() {
        XCTAssertTrue(ClaudeInputPromptEvidence.isPlainInputPrompt(message: "Claude is waiting for your input", type: "idle_prompt"))
        XCTAssertTrue(ClaudeInputPromptEvidence.isPlainInputPrompt(message: "anything", type: "idle_prompt"))
        XCTAssertTrue(ClaudeInputPromptEvidence.isPlainInputPrompt(message: "Claude is waiting for your input", type: nil),
                      "a build without the type: the exact message")
        XCTAssertFalse(ClaudeInputPromptEvidence.isPlainInputPrompt(message: "Claude is waiting for your input", type: "permission_prompt"))
        XCTAssertFalse(ClaudeInputPromptEvidence.isPlainInputPrompt(message: "Claude is waiting for your input",
                                                                    type: "elicitation_dialog"))
        XCTAssertFalse(ClaudeInputPromptEvidence.isPlainInputPrompt(message: "Still waiting on the build", type: nil),
                       "mentions waiting, says nothing about the prompt")
        XCTAssertFalse(ClaudeInputPromptEvidence.isPlainInputPrompt(message: nil, type: nil))
    }
}
