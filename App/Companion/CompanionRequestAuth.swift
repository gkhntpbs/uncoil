import CryptoKit
import Foundation

// Who sent a request to the bridge, and how they proved it.
//
// Two ways in:
//
// - A signed request (`CompanionSigning`): device id, timestamp, nonce and an
//   HMAC over the request with a key derived from the device's token hash —
//   the value this Mac has always stored. The token never crosses the
//   network. Every current client signs everything.
// - `Authorization: Bearer <token>`, what clients built before signing send.
//   Still accepted for the routes that only read, so an older iPhone or watch
//   keeps showing what it showed; never for a route that acts on the Mac
//   (`requireSignature`), because a bearer token on plain HTTP is readable by
//   anyone on the network, and whoever reads it could act.

/// The result of authenticating one request.
struct CompanionRequestAuthResult {
    var device: CompanionDevice?
    /// True when the request was signed, false for a bearer token.
    var signed = false
    /// What to answer when `device` is nil.
    var failure: CompanionHTTPResponse = .error(401, "unauthorized")

    static func refused(_ response: CompanionHTTPResponse) -> CompanionRequestAuthResult {
        CompanionRequestAuthResult(device: nil, failure: response)
    }
}

/// Signature nonces already used, per device, for as long as the timestamp
/// window could let the same request through again.
///
/// Unlike the action-body ledger it never forgets a live nonce to make room:
/// a device that fills its share within the window is told to slow down,
/// and nobody else is affected.
struct CompanionSignatureNonceLedger: Equatable {
    /// Two windows and a margin: a nonce is kept until its timestamp could no
    /// longer pass, whichever way the clocks were off.
    static let lifetime: TimeInterval = 2 * CompanionSigning.window + 30
    /// Per device. A connected watch signs a few requests a minute.
    static let capacityPerDevice = 512

    enum Use: Equatable {
        case fresh
        case replayed
        case full
    }

    private var seen: [UUID: [String: Date]] = [:]

    mutating func use(_ nonce: String, device: UUID, now: Date) -> Use {
        var mine = (seen[device] ?? [:]).filter { now.timeIntervalSince($0.value) < Self.lifetime }
        defer { seen[device] = mine.isEmpty ? nil : mine }
        if mine[nonce] != nil { return .replayed }
        guard mine.count < Self.capacityPerDevice else { return .full }
        mine[nonce] = now
        return .fresh
    }
}

/// Refusals written to the audit log, per device, per minute.
///
/// A device that keeps knocking — a switch turned off, a grant withdrawn, a
/// rate limit — would otherwise write a line per request. The first
/// `perMinute` refusals in a minute are written as they come; the rest are
/// counted, and one summary line with the count is written ahead of that
/// device's next refusal in a later minute.
struct CompanionAuditThrottle: Equatable {
    static let perMinute = 10
    static let window: TimeInterval = 60

    private struct Slot: Equatable {
        var start: Date
        var written: Int
        var suppressed: Int
    }

    private var slots: [UUID: Slot] = [:]

    /// The lines to write for this refusal: none, the refusal, or a summary
    /// of the last minute followed by the refusal.
    mutating func admit(_ entry: CompanionAuditEntry, now: Date) -> [CompanionAuditEntry] {
        var lines: [CompanionAuditEntry] = []
        var slot = slots[entry.deviceID] ?? Slot(start: now, written: 0, suppressed: 0)
        if now.timeIntervalSince(slot.start) >= Self.window {
            if slot.suppressed > 0 {
                lines.append(CompanionAuditEntry(
                    deviceID: entry.deviceID, action: "audit.suppressed", target: nil, decision: "deny",
                    errorCode: "audit_rate_limited", detail: "suppressed=\(slot.suppressed)"
                ))
            }
            slot = Slot(start: now, written: 0, suppressed: 0)
        }
        if slot.written < Self.perMinute {
            slot.written += 1
            lines.append(entry)
        } else {
            slot.suppressed += 1
        }
        slots[entry.deviceID] = slot
        if slots.count > 64 {
            slots = slots.filter { now.timeIntervalSince($0.value.start) < Self.window || $0.value.suppressed > 0 }
        }
        return lines
    }
}

extension CompanionBridge {
    /// A key no device has: an unknown device id costs the same HMAC as a
    /// known one, so the answer's timing does not say which ids exist.
    private static let decoyKey = SymmetricKey(size: .bits256)

    /// Authenticates a request by signature, or by bearer token unless
    /// `requireSignature`. A bearer token on a route that requires a
    /// signature authenticates the device (so the refusal can be written
    /// down with it) but `signed` is false: the caller refuses.
    func authorize(_ request: CompanionHTTPRequest) -> CompanionRequestAuthResult {
        let signatureHeaders = [CompanionSigning.deviceHeader, CompanionSigning.timestampHeader,
                                CompanionSigning.nonceHeader, CompanionSigning.signatureHeader]
        if signatureHeaders.contains(where: { request.header($0) != nil }) {
            let result = verifySignature(request)
            if result.device == nil { logRefusal(request, result.failure) }
            return result
        }
        guard let token = request.bearerToken, let device = devices.authenticate(token: token) else {
            // A request with no credential at all is a probe looking for the
            // Mac — every reconnect sends a few — not worth a line.
            if request.bearerToken != nil { logRefusal(request, .error(401, "unauthorized")) }
            return .refused(.error(401, "unauthorized"))
        }
        return CompanionRequestAuthResult(device: device, signed: false)
    }

    private func verifySignature(_ request: CompanionHTTPRequest) -> CompanionRequestAuthResult {
        let unauthorized = CompanionRequestAuthResult.refused(.error(401, "unauthorized"))
        // A signed client never sends its token; both at once is not a client
        // of ours.
        guard request.header("authorization") == nil,
              let rawDevice = request.header(CompanionSigning.deviceHeader),
              let timestamp = request.header(CompanionSigning.timestampHeader),
              let nonce = request.header(CompanionSigning.nonceHeader),
              let rawSignature = request.header(CompanionSigning.signatureHeader),
              CompanionNonce.isValid(nonce),
              (1...12).contains(timestamp.count), timestamp.allSatisfy(\.isASCII), let seconds = Int(timestamp),
              let presented = CompanionSigning.decodeBase64URL(rawSignature), presented.count == 32
        else { return unauthorized }
        let device = UUID(uuidString: rawDevice).flatMap { id in devices.devices.first { $0.id == id } }
        let key = device.flatMap { CompanionSigning.key(tokenHashHex: $0.tokenHash) } ?? Self.decoyKey
        let expected = CompanionSigning.mac(key: key, method: request.method, path: request.path,
                                            timestamp: timestamp, nonce: nonce, body: request.body)
        // Constant time, and the comparison runs whether or not the device exists.
        let matches = CompanionSecurity.constantTimeEqual(expected, presented)
        guard matches, let device else { return unauthorized }
        let now = clock()
        guard abs(now.timeIntervalSince1970 - TimeInterval(seconds)) <= CompanionSigning.window else {
            var response = CompanionHTTPResponse.error(401, "the request's time is more than two minutes from the Mac's clock")
            response.headers.append((CompanionSigning.authErrorHeader, CompanionSigning.clockSkewError))
            return .refused(response)
        }
        switch signatureNonces.use(nonce, device: device.id, now: now) {
        case .fresh:
            return CompanionRequestAuthResult(device: device, signed: true)
        case .replayed:
            // Not 401: a request a network stack resent on its own must not
            // read as "unpaired" to the device.
            return .refused(.error(409, "this request was already received"))
        case .full:
            var response = CompanionHTTPResponse.error(429, "too many requests; wait a minute")
            response.headers.append(("Retry-After", "60"))
            return .refused(response)
        }
    }
}
