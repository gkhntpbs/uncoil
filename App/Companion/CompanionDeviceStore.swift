import Foundation

/// A paired iPhone. The watch is reached through it, so it is not a device of
/// its own in v1.
struct CompanionDevice: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    /// Hex SHA-256 of the bearer token. The token itself is never stored.
    var tokenHash: String
    var createdAt: Date
    var lastSeenAt: Date?
}

/// The paired devices, in `companion-devices.json` under the data directory.
///
/// A file of its own rather than a key in `settings.json`: it is a fact about
/// this Mac, it must never travel in an interface preset or a settings backup,
/// and it is written with owner-only permissions. It holds no secret that
/// would let anyone authenticate — only hashes of 256-bit random tokens.
@MainActor
final class CompanionDeviceStore: ObservableObject {
    static let fileName = "companion-devices.json"
    static let schemaVersion = 1
    /// More than anyone needs; a bound so a pairing loop cannot grow the file.
    static let maxDevices = 16

    @Published private(set) var devices: [CompanionDevice] = []
    private let fileURL: URL?

    /// `directory: nil` keeps everything in memory — what the tests use.
    init(directory: URL?) {
        fileURL = directory?.appendingPathComponent(Self.fileName)
        load()
    }

    /// Adds a device and returns the token to hand to it, once.
    func register(name: String, now: Date = Date()) -> (device: CompanionDevice, token: String)? {
        guard devices.count < Self.maxDevices else { return nil }
        let token = CompanionSecurity.newToken()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let device = CompanionDevice(
            id: UUID(),
            name: trimmed.isEmpty ? "iPhone" : String(trimmed.prefix(64)),
            tokenHash: CompanionSecurity.hash(token: token),
            createdAt: now
        )
        devices.append(device)
        save()
        return (device, token)
    }

    /// The device a presented token belongs to, if any. Every stored hash is
    /// compared in constant time, and the loop does not stop at a match, so the
    /// answer's timing says nothing about which device or how many there are.
    func authenticate(token: String) -> CompanionDevice? {
        guard !token.isEmpty else { return nil }
        let presented = Data(CompanionSecurity.hash(token: token).utf8)
        var match: CompanionDevice?
        for device in devices where CompanionSecurity.constantTimeEqual(presented, Data(device.tokenHash.utf8)) {
            match = device
        }
        return match
    }

    /// Notes that a device was seen. Written at most once a minute per device.
    func touch(_ id: UUID, now: Date = Date()) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        if let last = devices[index].lastSeenAt, now.timeIntervalSince(last) < 60 { return }
        devices[index].lastSeenAt = now
        save()
    }

    func revoke(_ id: UUID) {
        devices.removeAll { $0.id == id }
        save()
    }

    func revokeAll() {
        devices.removeAll()
        save()
    }

    // MARK: - Persistence

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let document = try? JSONDecoder().decode(VersionedDocument<[LenientDevice]>.self, from: data),
              document.schemaVersion <= Self.schemaVersion
        else { return }
        devices = document.payload.compactMap(\.device)
    }

    private func save() {
        guard let fileURL else { return }
        let document = VersionedDocument(
            schemaVersion: Self.schemaVersion,
            payload: devices.map(LenientDevice.init)
        )
        guard let data = try? JSONEncoder().encode(document) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    /// One entry that fails to decode drops that entry, not the whole list.
    private struct LenientDevice: Codable, Equatable {
        var device: CompanionDevice?

        init(_ device: CompanionDevice) { self.device = device }

        init(from decoder: Decoder) throws {
            device = try? CompanionDevice(from: decoder)
        }

        func encode(to encoder: Encoder) throws {
            try device?.encode(to: encoder)
        }
    }
}
