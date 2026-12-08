import Foundation

/// A project's vault: item metadata on disk at
/// `projects/<projectID>/vault/items.json`, secret values in the Keychain, and
/// an append-only trail of agent reads in `vault/reads.jsonl`.
///
/// Nothing this type writes to disk contains a value. Every path that
/// touches a value — set, read, delete — goes through the backend.
@MainActor
final class VaultStore: ObservableObject {
    @Published private(set) var document = VaultDocument()
    @Published private(set) var reads: [VaultReadRecord] = []

    let projectID: UUID
    let directory: URL
    let backend: VaultSecretBackend
    private(set) var isReadOnly = false

    /// How many reads the trail keeps in memory and on disk.
    static let readHistoryLimit = 500

    // MARK: - Shared instances

    private static var cache: [UUID: VaultStore] = [:]

    /// The backend the app uses: the Keychain, except under UI testing, where
    /// a launch must never read or write the user's real keychain.
    static let appBackend: VaultSecretBackend = LaunchConfig.shared.isUITesting
        ? InMemoryVaultBackend()
        : KeychainVaultBackend()

    static func shared(for projectID: UUID) -> VaultStore {
        if let existing = cache[projectID] { return existing }
        let store = VaultStore(projectID: projectID, backend: appBackend)
        cache[projectID] = store
        return store
    }

    static func install(_ store: VaultStore) {
        cache[store.projectID] = store
    }

    static func forget(projectID: UUID) {
        cache[projectID] = nil
    }

    init(projectID: UUID, dataDirectory: URL? = nil, backend: VaultSecretBackend) {
        self.projectID = projectID
        self.backend = backend
        directory = (dataDirectory ?? ProjectStore.defaultDirectory())
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(projectID.uuidString, isDirectory: true)
            .appendingPathComponent("vault", isDirectory: true)
        load()
    }

    var itemsURL: URL { directory.appendingPathComponent("items.json") }
    var readsURL: URL { directory.appendingPathComponent("reads.jsonl") }

    // MARK: - Items

    var items: [VaultItem] {
        document.items.elements.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    func item(id: UUID) -> VaultItem? {
        document.items.elements.first { $0.id == id }
    }

    /// Adds an item and stores its values. `values` is keyed by field id;
    /// fields without a value are kept as empty slots.
    @discardableResult
    func add(_ item: VaultItem, values: [UUID: String] = [:]) -> VaultItem {
        document.items.elements.append(item)
        for (fieldID, value) in values where item.field(id: fieldID) != nil {
            setValue(value, itemID: item.id, fieldID: fieldID)
        }
        save()
        return item
    }

    /// Writes edited metadata back. Fields that were removed lose their
    /// stored values too.
    func update(_ item: VaultItem, now: Date = .now) {
        guard let index = document.items.elements.firstIndex(where: { $0.id == item.id }) else { return }
        let removed = Set(document.items.elements[index].fields.map(\.id)).subtracting(item.fields.map(\.id))
        for fieldID in removed {
            backend.delete(account: VaultItem.account(projectID: projectID, itemID: item.id, fieldID: fieldID))
        }
        var updated = item
        updated.updatedAt = now
        document.items.elements[index] = updated
        save()
    }

    func delete(id: UUID) {
        guard let item = item(id: id) else { return }
        for field in item.fields {
            backend.delete(account: VaultItem.account(projectID: projectID, itemID: id, fieldID: field.id))
        }
        document.items.elements.removeAll { $0.id == id }
        save()
    }

    /// Removes every item and value — for when the project itself is removed.
    func deleteEverything() {
        for item in document.items.elements { delete(id: item.id) }
        try? FileManager.default.removeItem(at: directory)
        reads = []
    }

    // MARK: - Values

    @discardableResult
    func setValue(_ value: String, itemID: UUID, fieldID: UUID) -> Bool {
        let title = item(id: itemID)?.title ?? ""
        let label = item(id: itemID)?.field(id: fieldID)?.label ?? ""
        return backend.set(
            Data(value.utf8),
            account: VaultItem.account(projectID: projectID, itemID: itemID, fieldID: fieldID),
            label: "Uncoil Vault: \(title) – \(label)"
        )
    }

    /// A field's value. For a TOTP field this is the seed — callers that
    /// hand something to an agent use `oneTimeCode` instead.
    func value(itemID: UUID, fieldID: UUID, interactive: Bool) -> String? {
        backend.read(
            account: VaultItem.account(projectID: projectID, itemID: itemID, fieldID: fieldID),
            interactive: interactive
        ).flatMap { String(data: $0, encoding: .utf8) }
    }

    func hasValue(itemID: UUID, fieldID: UUID) -> Bool {
        value(itemID: itemID, fieldID: fieldID, interactive: false)?.isEmpty == false
    }

    /// The current code of a TOTP field, or nil when the seed is missing or
    /// unreadable.
    func oneTimeCode(itemID: UUID, fieldID: UUID, interactive: Bool, at date: Date = .now) -> (code: String, validFor: Int)? {
        guard item(id: itemID)?.field(id: fieldID)?.kind == .totp,
              let seed = value(itemID: itemID, fieldID: fieldID, interactive: interactive),
              let parameters = TOTP.parameters(from: seed) else { return nil }
        return TOTP.code(parameters, at: date)
    }

    // MARK: - Agent reads

    /// Records one agent read: ids and the outcome, never the value.
    func recordAgentRead(
        itemID: UUID, fieldID: UUID?, sessionID: UUID?, sessionTitle: String?,
        action: String, outcome: VaultReadRecord.Outcome, at date: Date = .now
    ) {
        let record = VaultReadRecord(
            at: date, itemID: itemID, fieldID: fieldID, sessionID: sessionID,
            sessionTitle: sessionTitle, action: action, outcome: outcome
        )
        reads.append(record)
        if reads.count > Self.readHistoryLimit { reads.removeFirst(reads.count - Self.readHistoryLimit) }
        if outcome == .allowed || outcome == .approved,
           let index = document.items.elements.firstIndex(where: { $0.id == itemID }) {
            document.items.elements[index].lastAgentReadAt = date
            save()
        }
        appendRead(record)
    }

    func reads(for itemID: UUID) -> [VaultReadRecord] {
        reads.filter { $0.itemID == itemID }.reversed()
    }

    // MARK: - Persistence

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func save() {
        guard !isReadOnly, let data = try? Self.encoder.encode(document) else { return }
        AtomicFile.write(data, to: itemsURL)
    }

    private func appendRead(_ record: VaultReadRecord) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var line = try? encoder.encode(record) else { return }
        line.append(0x0a)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: readsURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: readsURL)
        }
    }

    private func load() {
        if let data = FileManager.default.contents(atPath: itemsURL.path) {
            if let decoded = try? Self.decoder.decode(VaultDocument.self, from: data),
               decoded.version <= VaultDocument.currentVersion {
                document = decoded
            } else {
                isReadOnly = true
            }
        }
        if let text = try? String(contentsOf: readsURL, encoding: .utf8) {
            reads = text.split(separator: "\n").suffix(Self.readHistoryLimit).compactMap {
                try? Self.decoder.decode(VaultReadRecord.self, from: Data($0.utf8))
            }
        }
    }
}
