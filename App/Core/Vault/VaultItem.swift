import Foundation

/// A project's vault metadata file. Secret values are never in it — they live
/// in the Keychain, keyed by `VaultItem.account(projectID:fieldID:)`.
struct VaultDocument: Codable, Equatable {
    static let currentVersion = 1

    var version = VaultDocument.currentVersion
    var items: LenientArray<VaultItem> = LenientArray(elements: [])
}

/// One vault entry: a test account, an API key, anything that must stay
/// secret. Everything on this type is safe to write to disk and to show in a
/// list; the secret fields only describe *which* secrets exist.
struct VaultItem: Identifiable, Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case login
        case apiKey = "api_key"
        case generic

        var title: String {
            switch self {
            case .login: String(localized: "Login")
            case .apiKey: String(localized: "API key")
            case .generic: String(localized: "Secret")
            }
        }

        var icon: String {
            switch self {
            case .login: "user"
            case .apiKey: "key"
            case .generic: "lock"
            }
        }
    }

    /// Who besides the user may read this item's secrets.
    enum AgentAccess: String, Codable, CaseIterable {
        /// Agents cannot read it and are not told it exists.
        case never
        /// Each agent read asks the user first.
        case ask
        /// Any verified session of this project may read it.
        case projectSessions = "project_sessions"
        /// The listed sessions may read it; any other session asks.
        case specificSessions = "specific_sessions"

        var title: String {
            switch self {
            case .never: String(localized: "Never")
            case .ask: String(localized: "Ask each time")
            case .projectSessions: String(localized: "Sessions of this project")
            case .specificSessions: String(localized: "Specific sessions")
            }
        }
    }

    let id: UUID
    var title: String
    var kind: Kind
    /// Non-secret, shown in lists: where the account is used.
    var url: String?
    /// Non-secret, shown in lists.
    var username: String?
    var fields: [VaultField]
    /// Non-secret notes about the item.
    var notes: String?
    var agentAccess: AgentAccess
    var allowedSessionIDs: [UUID]
    var createdAt: Date
    var updatedAt: Date
    var lastAgentReadAt: Date?

    init(
        id: UUID = UUID(),
        title: String,
        kind: Kind = .login,
        url: String? = nil,
        username: String? = nil,
        fields: [VaultField] = [],
        notes: String? = nil,
        agentAccess: AgentAccess = .never,
        allowedSessionIDs: [UUID] = [],
        createdAt: Date = .now,
        updatedAt: Date = .now,
        lastAgentReadAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.url = url
        self.username = username
        self.fields = fields
        self.notes = notes
        self.agentAccess = agentAccess
        self.allowedSessionIDs = allowedSessionIDs
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastAgentReadAt = lastAgentReadAt
    }

    func field(id: UUID) -> VaultField? { fields.first { $0.id == id } }

    /// A field by id, or by label (case-insensitive) — agents name fields
    /// either way.
    func field(idOrLabel key: String) -> VaultField? {
        if let id = UUID(uuidString: key), let field = field(id: id) { return field }
        return fields.first { $0.label.caseInsensitiveCompare(key) == .orderedSame }
    }

    /// The Keychain account a field's value is stored under.
    static func account(projectID: UUID, itemID: UUID, fieldID: UUID) -> String {
        "\(projectID.uuidString)/\(itemID.uuidString)/\(fieldID.uuidString)"
    }
}

/// Describes one secret value of an item. The value itself is in the Keychain.
struct VaultField: Identifiable, Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case password
        case secret
        /// A TOTP seed (base32 or an `otpauth://` URI). Only generated codes
        /// are ever handed out — never the seed.
        case totp

        var title: String {
            switch self {
            case .password: String(localized: "Password")
            case .secret: String(localized: "Secret")
            case .totp: String(localized: "One-time code (TOTP)")
            }
        }
    }

    let id: UUID
    var label: String
    var kind: Kind

    init(id: UUID = UUID(), label: String, kind: Kind) {
        self.id = id
        self.label = label
        self.kind = kind
    }
}

/// One agent read, as recorded in the item's audit trail. Ids and outcomes
/// only — never a value.
struct VaultReadRecord: Codable, Equatable, Identifiable {
    enum Outcome: String, Codable {
        /// Allowed by the item's policy without asking.
        case allowed
        /// The user approved the request.
        case approved
        case denied
        /// Allowed, but the value could not be read (keychain locked, …).
        case failed
    }

    var id: UUID = UUID()
    let at: Date
    let itemID: UUID
    let fieldID: UUID?
    let sessionID: UUID?
    let sessionTitle: String?
    let action: String
    let outcome: Outcome
}
