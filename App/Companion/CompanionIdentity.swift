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
}
