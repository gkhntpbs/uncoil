import CryptoKit
import Foundation

// Request signing for the companion bridge.
//
// The bridge speaks plain HTTP on the local network, so a bearer token in a
// header is readable by anyone who can see the traffic — and whoever holds it
// can act as the device. A signed request carries no token at all: the
// device proves it holds the token by an HMAC over the request, made with a
// key derived from it, and the HMAC is good for exactly that request, once,
// within a couple of minutes.
//
//   key       = HKDF-SHA256(ikm: SHA256(token), salt: "uncoil-companion",
//                           info: "uncoil-companion-request-signing-v1", 32 bytes)
//   canonical = METHOD \n PATH \n TIMESTAMP \n NONCE \n hex(SHA256(body))
//   signature = base64url(HMAC-SHA256(key, canonical))
//
// sent as `X-Uncoil-Device` (the device id), `X-Uncoil-Timestamp` (Unix
// seconds), `X-Uncoil-Nonce` and `X-Uncoil-Signature`.
//
// The key is derived from SHA256(token) rather than from the token itself
// because SHA256(token) is what the Mac has always stored: every device paired
// before signing existed can sign with its existing token, and the Mac can
// verify it, without pairing again and without the token ever crossing the
// network again.
//
// Foundation and CryptoKit only: compiled into the Mac app, the iPhone app,
// its Local Push extension and the watch app.

/// One device's credential as a client holds it.
struct CompanionCredential: Equatable, Sendable {
    var deviceID: String
    var token: String
}

enum CompanionSigning {
    static let deviceHeader = "X-Uncoil-Device"
    static let timestampHeader = "X-Uncoil-Timestamp"
    static let nonceHeader = "X-Uncoil-Nonce"
    static let signatureHeader = "X-Uncoil-Signature"
    /// On a `401` for a timestamp outside the window, so the client can tell
    /// "your clock is off" from "you are not paired".
    static let authErrorHeader = "X-Uncoil-Auth-Error"
    static let clockSkewError = "clock_skew"

    /// How far a request's timestamp may be from the Mac's clock, either way.
    static let window: TimeInterval = 120

    static let salt = Data("uncoil-companion".utf8)
    static let info = Data("uncoil-companion-request-signing-v1".utf8)

    /// The signing key for a token hash (raw SHA-256 bytes).
    static func key(tokenHash: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: tokenHash),
            salt: salt,
            info: info,
            outputByteCount: 32
        )
    }

    /// The signing key, as a device derives it from its token.
    static func key(token: String) -> SymmetricKey {
        key(tokenHash: Data(SHA256.hash(data: Data(token.utf8))))
    }

    /// The signing key, as the Mac derives it from the stored hex hash.
    static func key(tokenHashHex hex: String) -> SymmetricKey? {
        guard hex.count == 64 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(32)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return key(tokenHash: Data(bytes))
    }

    static func bodyHash(_ body: Data) -> String {
        SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
    }

    static func canonical(method: String, path: String, timestamp: String, nonce: String, body: Data) -> Data {
        Data([method, path, timestamp, nonce, bodyHash(body)].joined(separator: "\n").utf8)
    }

    static func mac(key: SymmetricKey, method: String, path: String, timestamp: String, nonce: String, body: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(
            for: canonical(method: method, path: path, timestamp: timestamp, nonce: nonce, body: body),
            using: key
        ))
    }

    static func signature(key: SymmetricKey, method: String, path: String, timestamp: String, nonce: String, body: Data) -> String {
        base64URL(mac(key: key, method: method, path: path, timestamp: timestamp, nonce: nonce, body: body))
    }

    /// The four headers for one request.
    ///
    /// `now` is this device's own clock, never a time the network told it: a
    /// device that adopted a time from a response could be made to sign a
    /// request dated in the future, which someone could hold back and send
    /// later. A clock more than `window` off is reported to the user instead.
    static func headers(
        credential: CompanionCredential,
        method: String,
        path: String,
        body: Data,
        now: Date,
        nonce: String = CompanionNonce.make()
    ) -> [String: String] {
        let timestamp = String(Int(now.timeIntervalSince1970.rounded(.down)))
        return [
            deviceHeader: credential.deviceID,
            timestampHeader: timestamp,
            nonceHeader: nonce,
            signatureHeader: signature(key: key(token: credential.token), method: method, path: path,
                                       timestamp: timestamp, nonce: nonce, body: body),
        ]
    }

    /// Decodes a base64url value without padding; nil for anything else.
    static func decodeBase64URL(_ value: String) -> Data? {
        guard !value.isEmpty, value.count <= 128, value.unicodeScalars.allSatisfy({
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
        }) else { return nil }
        var text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        return Data(base64Encoded: text)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
