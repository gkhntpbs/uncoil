import CryptoKit
import Foundation

/// RFC 6238 time-based one-time passwords, written here so the vault can hand
/// out a current code without handing out the seed.
enum TOTP {
    enum Algorithm: String, Equatable {
        case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512"
    }

    struct Parameters: Equatable {
        var secret: Data
        var algorithm: Algorithm = .sha1
        var digits: Int = 6
        var period: Int = 30
    }

    /// Reads either a bare base32 seed ("JBSW Y3DP …", spaces and case
    /// ignored) or an `otpauth://totp/…?secret=…` URI.
    static func parameters(from seed: String) -> Parameters? {
        let trimmed = seed.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("otpauth://") {
            guard let components = URLComponents(string: trimmed),
                  components.host?.lowercased() == "totp" else { return nil }
            let items = Dictionary(
                (components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") },
                uniquingKeysWith: { first, _ in first }
            )
            guard let secret = items["secret"].flatMap(base32Decode) else { return nil }
            var parameters = Parameters(secret: secret)
            if let raw = items["algorithm"], let algorithm = Algorithm(rawValue: raw.uppercased()) {
                parameters.algorithm = algorithm
            }
            if let digits = items["digits"].flatMap(Int.init), (6...8).contains(digits) {
                parameters.digits = digits
            }
            if let period = items["period"].flatMap(Int.init), (1...300).contains(period) {
                parameters.period = period
            }
            return parameters
        }
        return base32Decode(trimmed).map { Parameters(secret: $0) }
    }

    /// The code valid at `date`, and how many seconds it stays valid.
    static func code(_ parameters: Parameters, at date: Date = .now) -> (code: String, validFor: Int) {
        let seconds = Int(date.timeIntervalSince1970)
        let counter = UInt64(seconds / parameters.period)
        let validFor = parameters.period - seconds % parameters.period
        return (code(parameters, counter: counter), validFor)
    }

    static func code(_ parameters: Parameters, counter: UInt64) -> String {
        var bigEndian = counter.bigEndian
        let message = Data(bytes: &bigEndian, count: MemoryLayout<UInt64>.size)
        let key = SymmetricKey(data: parameters.secret)
        let digest: [UInt8]
        switch parameters.algorithm {
        case .sha1: digest = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: digest = Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: digest = Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }
        let offset = Int(digest[digest.count - 1] & 0x0f)
        let binary = (UInt32(digest[offset] & 0x7f) << 24)
            | (UInt32(digest[offset + 1]) << 16)
            | (UInt32(digest[offset + 2]) << 8)
            | UInt32(digest[offset + 3])
        var modulus: UInt32 = 1
        for _ in 0..<parameters.digits { modulus *= 10 }
        let value = binary % modulus
        let text = String(value)
        return String(repeating: "0", count: max(0, parameters.digits - text.count)) + text
    }

    /// RFC 4648 base32, forgiving about case, spaces, dashes and padding.
    static func base32Decode(_ string: String) -> Data? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var lookup: [Character: UInt8] = [:]
        for (index, character) in alphabet.enumerated() { lookup[character] = UInt8(index) }
        let cleaned = string.uppercased().filter { !" -=\t\n".contains($0) }
        guard !cleaned.isEmpty else { return nil }
        var bytes: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for character in cleaned {
            guard let value = lookup[character] else { return nil }
            buffer = (buffer << 5) | UInt32(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8((buffer >> UInt32(bits)) & 0xff))
            }
        }
        return Data(bytes)
    }
}
