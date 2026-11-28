import CryptoKit
import Foundation
import Security

/// The secrets of the companion channel: pairing codes, bearer tokens, and the
/// one-way hash that is all the Mac keeps of a token.
///
/// The token is 256 bits from the system CSPRNG, so a plain SHA-256 of it is
/// enough — there is nothing to brute-force that a salt or a slow hash would
/// protect. What matters is that the stored value cannot be replayed as the
/// token, and that comparing it leaks no timing.
enum CompanionSecurity {
    /// Random bytes from `SecRandomCopyBytes`. Falls back to the system RNG,
    /// which on Apple platforms is the same CSPRNG, should the call ever fail.
    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
            var generator = SystemRandomNumberGenerator()
            for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max, using: &generator) }
        }
        return Data(bytes)
    }

    /// A six-digit code, uniformly distributed over 000000–999999.
    ///
    /// Rejection sampling rather than `% 1_000_000`: a 32-bit value reduced
    /// modulo a million favours the low codes very slightly, and there is no
    /// reason to accept any bias in a secret.
    static func pairingCode() -> String {
        let limit = UInt32.max - (UInt32.max % 1_000_000)
        while true {
            let value = randomBytes(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            guard value < limit else { continue }
            return String(format: "%06u", value % 1_000_000)
        }
    }

    /// A bearer token: 32 random bytes, base64url without padding (43 chars).
    static func newToken() -> String {
        base64URL(randomBytes(32))
    }

    /// Lower-case hex SHA-256 of a token — the only form ever written to disk.
    static func hash(token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Compares two byte strings in time that depends only on their lengths.
    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in 0..<lhs.count {
            difference |= lhs[lhs.startIndex + index] ^ rhs[rhs.startIndex + index]
        }
        return difference == 0
    }

    static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        constantTimeEqual(Data(lhs.utf8), Data(rhs.utf8))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
