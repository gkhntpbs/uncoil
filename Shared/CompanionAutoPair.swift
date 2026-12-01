import CryptoKit
import Foundation
import Security

// Pairing by approval: the wire shapes, the confirmation code, and the client
// requests a watch sends to pair without typing anything.
//
// A watch cannot browse Bonjour (Apple TN3135), so it finds the Mac by asking
// every address of its own subnet a cheap, unauthenticated `GET /v1/hello`
// (see `CompanionScan.swift`). It then asks the Mac it picked to pair
// (`POST /v1/pair/request`); the Mac shows the request — a notification with
// Allow and Deny, and the same in the status popover and Settings — together
// with a short confirmation code that the watch shows too. The watch polls
// `GET /v1/pair/request/{requestID}` and, once the request is allowed, collects
// its token, exactly once.
//
// Compiled into the Mac app (the unit suite runs these requests against the
// real bridge on loopback) and into the watch app. Foundation, CryptoKit and
// Security only.

extension CompanionWire {
    /// `GET`, unauthenticated: who is listening here. Reveals no secret.
    static let helloPath = "/v1/hello"
    /// `POST`: a device asks to pair; the user allows or denies it on the Mac.
    static let pairRequestPath = "/v1/pair/request"
    /// `GET /v1/pair/request/{requestID}`: the state of that request.
    static let pairRequestPrefix = "/v1/pair/request/"
    /// The `service` field of every hello — tells the bridge from anything
    /// else that happens to answer on the port.
    static let helloService = "uncoil"
    /// The `pairing` field of a hello from a Mac that takes approval requests.
    static let pairingApproval = "approval"
    /// What `CompanionStatus.capabilities` lists for a Mac with approval pairing.
    static let capabilityApprovalPairing = "approvalPairing"
    /// Digits in the confirmation code both screens show.
    static let confirmationCodeLength = 4
    /// The request id: base64url of at least 16 random bytes (128 bits).
    static let requestIDMinLength = 22
    static let requestIDMaxLength = 64
}

/// `GET /v1/hello`. Nothing in it is a secret: the Mac's id is already in a
/// header of every response and its name in Bonjour.
struct CompanionHello: Codable, Equatable, Sendable {
    var service: String
    var macID: String
    var macName: String
    var v: Int
    /// `approval` when the Mac takes `POST /v1/pair/request`; absent otherwise.
    var pairing: String?

    var supportsApproval: Bool { pairing == CompanionWire.pairingApproval }
}

/// `POST /v1/pair/request` body.
struct CompanionApprovalRequest: Codable, Equatable, Sendable {
    var deviceName: String
    var deviceKind: CompanionDeviceKind
    /// Chosen by the device: at least 128 random bits, base64url. Whoever
    /// knows it can collect the token once the request is allowed, so it is
    /// never shown anywhere and never logged.
    var requestID: String
    /// Random as well, and public: mixed into the confirmation code, so the
    /// code is not a function of the secret id alone.
    var publicNonce: String
}

/// Where a pairing request stands, as `GET /v1/pair/request/{id}` reports it.
enum CompanionApprovalState: String, Codable, Equatable, Sendable {
    /// Waiting for someone to click Allow or Deny on the Mac.
    case pending
    /// Allowed. This answer carries the token; the next one will not.
    case approved
    /// Denied on the Mac.
    case denied
    /// Nobody answered in time, or the bridge stopped.
    case expired
    /// Allowed and already collected: the token went out once.
    case consumed
    /// Allowed, but the Mac could not add the device (too many paired).
    case failed
    /// A state this build does not know.
    case unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = CompanionApprovalState(rawValue: raw) ?? .unknown
    }

    /// The request will not change any more.
    var isFinal: Bool { self != .pending }
}

/// The answer to `POST /v1/pair/request` and to every poll.
struct CompanionApprovalStatus: Codable, Equatable, Sendable {
    var state: CompanionApprovalState
    var confirmationCode: String?
    var expiresAt: Date?
    /// Only with `approved`, and only once.
    var pairing: CompanionPairResponse?
    /// A sentence for the user, with `failed`.
    var message: String?
}

/// The confirmation code, and the random values a device makes for a request.
enum CompanionApprovalCode {
    /// Four digits from a hash of the request id and the public nonce. The
    /// Mac and the watch compute it on their own, so a request that shows the
    /// same code on both screens is the request this watch sent.
    static func confirmationCode(requestID: String, publicNonce: String) -> String {
        let digest = SHA256.hash(data: Data("uncoil-pair-v1|\(requestID)|\(publicNonce)".utf8))
        let value = digest.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        var modulus: UInt64 = 1
        for _ in 0..<CompanionWire.confirmationCodeLength { modulus *= 10 }
        return String(format: "%0\(CompanionWire.confirmationCodeLength)llu", value % modulus)
    }

    /// `1234` → `12 34`, easier to compare at a glance.
    static func grouped(_ code: String) -> String {
        guard code.count == 4 else { return code }
        return "\(code.prefix(2)) \(code.suffix(2))"
    }

    /// A fresh request id: 32 random bytes, base64url (43 characters, 256 bits).
    static func newRequestID() -> String { base64URL(randomBytes(32)) }

    /// A fresh public nonce: 16 random bytes, base64url.
    static func newNonce() -> String { base64URL(randomBytes(16)) }

    /// Whether a request id is long enough and plain base64url — the Mac
    /// refuses anything else, so a careless client cannot pick a guessable one.
    static func isValidRequestID(_ id: String) -> Bool {
        (CompanionWire.requestIDMinLength...CompanionWire.requestIDMaxLength).contains(id.count)
            && id.unicodeScalars.allSatisfy { scalar in
                switch scalar {
                case "A"..."Z", "a"..."z", "0"..."9", "-", "_": true
                default: false
                }
            }
    }

    static func isValidNonce(_ nonce: String) -> Bool {
        (8...64).contains(nonce.count) && nonce.unicodeScalars.allSatisfy { $0.isASCII && !$0.properties.isWhitespace }
    }

    private static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
            var generator = SystemRandomNumberGenerator()
            for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max, using: &generator) }
        }
        return Data(bytes)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Client

extension CompanionBridgeClient {
    /// `GET /v1/hello`, for the subnet scan. Never throws: anything that is
    /// not a bridge reads as nothing, and the error kind only says whether
    /// some host answered at all (a refused connection) — which is worth
    /// trying the other ports on.
    static func hello(host: String, port: UInt16, session: URLSession, timeout: TimeInterval) async -> CompanionScanProbeResult {
        guard let base = baseURL(host: host, port: port) else { return .silent }
        var request = URLRequest(url: base.appendingPathComponent(String(CompanionWire.helloPath.dropFirst())))
        request.timeoutInterval = timeout
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .refused }
            if http.statusCode == 200,
               let hello = try? JSONDecoder().decode(CompanionHello.self, from: data),
               hello.service == CompanionWire.helloService {
                return .bridge(hello)
            }
            // An Uncoil that predates the hello still names itself in a header.
            if let macID = http.value(forHTTPHeaderField: CompanionWire.macIDHeader) {
                return .legacyBridge(macID: macID)
            }
            return .refused
        } catch let error as URLError where error.code == .cannotConnectToHost {
            return .refused
        } catch {
            return .silent
        }
    }

    /// `POST /v1/pair/request`.
    static func requestApproval(
        host: String,
        port: UInt16,
        request body: CompanionApprovalRequest,
        session: URLSession
    ) async throws -> CompanionApprovalStatus {
        guard let base = baseURL(host: host, port: port) else {
            throw CompanionLinkError.message("That address is not valid.")
        }
        var request = URLRequest(url: base.appendingPathComponent(String(CompanionWire.pairRequestPath.dropFirst())))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        return try decodeApproval(data: data, response: response)
    }

    /// `GET /v1/pair/request/{requestID}`.
    static func approvalStatus(
        host: String,
        port: UInt16,
        requestID: String,
        session: URLSession
    ) async throws -> CompanionApprovalStatus {
        guard let base = baseURL(host: host, port: port) else {
            throw CompanionLinkError.message("That address is not valid.")
        }
        var request = URLRequest(url: base.appendingPathComponent(String(CompanionWire.pairRequestPrefix.dropFirst()) + requestID))
        request.timeoutInterval = 10
        let (data, response) = try await session.data(for: request)
        return try decodeApproval(data: data, response: response)
    }

    private static func decodeApproval(data: Data, response: URLResponse) throws -> CompanionApprovalStatus {
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if status == 404 { return CompanionApprovalStatus(state: .expired) }
        guard (200..<300).contains(status) else {
            let detail = (try? JSONDecoder().decode(CompanionErrorBody.self, from: data))?.error
            throw CompanionLinkError.http(status, approvalMessage(status: status, server: detail))
        }
        var body = try CompanionWire.makeDecoder().decode(CompanionApprovalStatus.self, from: data)
        if body.pairing?.macID == nil { body.pairing?.macID = http?.value(forHTTPHeaderField: CompanionWire.macIDHeader) }
        return body
    }

    /// The user-facing reason a request could not be made.
    static func approvalMessage(status: Int, server: String?) -> String {
        switch status {
        case 429: "Too many requests. Wait a minute, then try again."
        case 503: "The Mac has too many open requests. Answer them on the Mac, then try again."
        default: server ?? "The Mac answered with HTTP \(status)."
        }
    }
}

/// One request for approval, from asking to the end: post it, then poll until
/// the Mac answers. Cancel the task to give up.
struct CompanionApprovalFlow {
    var host: String
    var port: UInt16
    var deviceName: String
    var deviceKind: CompanionDeviceKind = .watch
    var requestID = CompanionApprovalCode.newRequestID()
    var publicNonce = CompanionApprovalCode.newNonce()
    var pollInterval: TimeInterval = 1.5

    var confirmationCode: String {
        CompanionApprovalCode.confirmationCode(requestID: requestID, publicNonce: publicNonce)
    }

    /// Posts the request and polls until it is final. `onPending` runs once,
    /// when the Mac has the request. A network error between polls is retried
    /// until the request's own expiry; anything final is returned.
    func run(
        session: URLSession,
        onPending: (CompanionApprovalStatus) async -> Void = { _ in }
    ) async throws -> CompanionApprovalStatus {
        let first = try await CompanionBridgeClient.requestApproval(
            host: host, port: port,
            request: CompanionApprovalRequest(deviceName: deviceName, deviceKind: deviceKind,
                                              requestID: requestID, publicNonce: publicNonce),
            session: session
        )
        if first.state.isFinal { return first }
        await onPending(first)
        let deadline = (first.expiresAt ?? Date().addingTimeInterval(120)).addingTimeInterval(10)
        while !Task.isCancelled {
            try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
            do {
                let answer = try await CompanionBridgeClient.approvalStatus(
                    host: host, port: port, requestID: requestID, session: session
                )
                if answer.state.isFinal { return answer }
            } catch let error as CompanionLinkError {
                throw error
            } catch {
                if Date() > deadline { throw error }
            }
            if Date() > deadline { return CompanionApprovalStatus(state: .expired) }
        }
        throw CancellationError()
    }
}
