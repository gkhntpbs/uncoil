import Foundation

/// A paired device: an iPhone, or an Apple Watch that connects to the Mac
/// itself.
struct CompanionDevice: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    /// Hex SHA-256 of the bearer token. The token itself is never stored.
    var tokenHash: String
    var createdAt: Date
    var lastSeenAt: Date?
    /// Absent from a file written before watches paired on their own: an
    /// iPhone, the only kind there was.
    var kind: CompanionDeviceKind = .iphone
    /// For a watch whose token an iPhone asked for: that iPhone. Asking again
    /// replaces the earlier watch token rather than piling up devices.
    var parentID: UUID? = nil
    /// This device may answer permission requests, when the Mac's switch for
    /// it is on too. Off for every device until granted in the device list.
    var mayAnswerPermissions = false
    /// This device may send preset replies, when the Mac's switch is on too.
    var mayQuickReply = false
}

extension CompanionDevice {
    private enum CodingKeys: String, CodingKey {
        case id, name, tokenHash, createdAt, lastSeenAt, kind, parentID, mayAnswerPermissions, mayQuickReply
    }

    /// Lenient for the fields added later: a missing or unreadable `kind`
    /// is an iPhone, a missing `parentID` is none.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        tokenHash = try c.decode(String.self, forKey: .tokenHash)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        lastSeenAt = (try? c.decodeIfPresent(Date.self, forKey: .lastSeenAt)) ?? nil
        kind = (try? c.decodeIfPresent(CompanionDeviceKind.self, forKey: .kind)) ?? .iphone
        parentID = (try? c.decodeIfPresent(UUID.self, forKey: .parentID)) ?? nil
        // A grant is only ever true when it was written true.
        mayAnswerPermissions = (try? c.decodeIfPresent(Bool.self, forKey: .mayAnswerPermissions)) ?? false
        mayQuickReply = (try? c.decodeIfPresent(Bool.self, forKey: .mayQuickReply)) ?? false
    }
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
    ///
    /// With a `parentID`, an earlier device of the same kind issued for that
    /// parent is replaced: an iPhone asking for its watch's token twice leaves
    /// one watch in the list, and the older token stops working.
    func register(
        name: String,
        kind: CompanionDeviceKind = .iphone,
        parentID: UUID? = nil,
        now: Date = Date()
    ) -> (device: CompanionDevice, token: String)? {
        var kept = devices
        if let parentID { kept.removeAll { $0.parentID == parentID && $0.kind == kind } }
        guard kept.count < Self.maxDevices else { return nil }
        let token = CompanionSecurity.newToken()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let device = CompanionDevice(
            id: UUID(),
            name: trimmed.isEmpty ? Self.defaultName(kind) : String(trimmed.prefix(64)),
            tokenHash: CompanionSecurity.hash(token: token),
            createdAt: now,
            kind: kind,
            parentID: parentID
        )
        devices = kept
        devices.append(device)
        save()
        return (device, token)
    }

    static func defaultName(_ kind: CompanionDeviceKind) -> String {
        switch kind {
        case .iphone: "iPhone"
        case .watch: "Apple Watch"
        }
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

    /// Grants or withdraws what a device may do beyond reading.
    func setGrants(_ id: UUID, answerPermissions: Bool? = nil, quickReplies: Bool? = nil) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        if let answerPermissions { devices[index].mayAnswerPermissions = answerPermissions }
        if let quickReplies { devices[index].mayQuickReply = quickReplies }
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
