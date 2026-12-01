import Foundation
import SystemConfiguration

/// This Mac's stable identity on the companion channel.
///
/// A random id, made once and kept in `companion-identity.json` in Uncoil's
/// data folder. It is what a paired iPhone recognises the Mac by — in the
/// Bonjour TXT record, in `/v1/status`, in the pairing answer, and in a header
/// on every response — so the Mac may change its address, its network, its
/// port or its Bonjour name without the phone having to pair again.
///
/// It is not a secret: anyone on the network can read it from Bonjour. It
/// grants nothing; the bearer token does that.
@MainActor
final class CompanionIdentityStore {
    static let fileName = "companion-identity.json"
    static let schemaVersion = 1

    let macID: String
    private let fileURL: URL?

    /// `directory: nil` keeps a fresh id in memory — what the tests use.
    init(directory: URL?) {
        fileURL = directory?.appendingPathComponent(Self.fileName)
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let document = try? JSONDecoder().decode(Document.self, from: data),
           Self.isValid(document.macID) {
            macID = document.macID
            return
        }
        macID = UUID().uuidString
        save()
    }

    private static func isValid(_ id: String) -> Bool {
        UUID(uuidString: id) != nil
    }

    private func save() {
        guard let fileURL else { return }
        let document = Document(schemaVersion: Self.schemaVersion, macID: macID)
        guard let data = try? JSONEncoder().encode(document) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private struct Document: Codable {
        var schemaVersion: Int
        var macID: String
    }

    /// The Mac's Bonjour host name, e.g. `Studio.local`, or nil when the
    /// system has none set. A phone falls back to it when its last address
    /// stops answering.
    nonisolated static func localHostName() -> String? {
        guard let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty else { return nil }
        return name + ".local"
    }

    /// The Mac's IPv4 addresses on its Wi-Fi and Ethernet interfaces — what
    /// a watch, which cannot browse Bonjour, is pointed at by hand. Loopback,
    /// link-local and tunnel interfaces are left out.
    nonisolated static func localIPv4Addresses() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var out: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  String(cString: entry.pointee.ifa_name).hasPrefix("en")
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if !text.hasPrefix("169.254."), !out.contains(text) { out.append(text) }
        }
        return out
    }
}
