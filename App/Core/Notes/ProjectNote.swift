import Foundation

/// Everything a project's notes file holds.
struct ProjectNotesDocument: Codable, Equatable {
    static let currentVersion = 1

    var version = ProjectNotesDocument.currentVersion
    /// Lenient so a note written by a newer build survives a round trip here.
    var notes: LenientArray<ProjectNote> = LenientArray(elements: [])
}

/// One note on a project: a title, some tags and an ordered list of blocks.
///
/// Notes are the user's own context — staging URLs, account names, prompt
/// snippets, release checklists — kept next to the project and inserted into a
/// session's prompt from the picker. They never live in the repository.
struct ProjectNote: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    /// A Tabler icon name, or nil for the default.
    var icon: String?
    var tags: [String]
    var isPinned: Bool
    var sortIndex: Double
    /// Whether agents may read this note over MCP. The user always sees it.
    var agentVisible: Bool
    var blocks: [NoteBlock]
    var createdAt: Date
    var updatedAt: Date
    /// Blocks of a kind this build cannot read, written back untouched.
    private var preservedBlocks: [JSONValue] = []

    init(
        id: UUID = UUID(),
        title: String,
        icon: String? = nil,
        tags: [String] = [],
        isPinned: Bool = false,
        sortIndex: Double = 0,
        agentVisible: Bool = true,
        blocks: [NoteBlock] = [],
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.tags = tags
        self.isPinned = isPinned
        self.sortIndex = sortIndex
        self.agentVisible = agentVisible
        self.blocks = blocks
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, icon, tags, isPinned, sortIndex, agentVisible, blocks, createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        sortIndex = try c.decodeIfPresent(Double.self, forKey: .sortIndex) ?? 0
        agentVisible = try c.decodeIfPresent(Bool.self, forKey: .agentVisible) ?? true
        // A block kind this build does not know is kept aside rather than
        // failing the whole note, and written back on the next save.
        let lenient = try c.decodeIfPresent(LenientArray<NoteBlock>.self, forKey: .blocks)
        blocks = lenient?.elements ?? []
        preservedBlocks = lenient?.preserved ?? []
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(icon, forKey: .icon)
        try c.encode(tags, forKey: .tags)
        try c.encode(isPinned, forKey: .isPinned)
        try c.encode(sortIndex, forKey: .sortIndex)
        try c.encode(agentVisible, forKey: .agentVisible)
        try c.encode(LenientArray(elements: blocks, preserved: preservedBlocks), forKey: .blocks)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    /// The text a whole note inserts: every block, in order, separated by a
    /// blank line.
    var insertableText: String {
        blocks
            .filter { !$0.insertableText(mode: .value).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { $0.insertableText(mode: .labelled) }
            .joined(separator: "\n\n")
    }

    /// Everything a search looks at, in one string per searchable part.
    var searchableTitle: String {
        ([title] + tags.map { "#\($0)" }).joined(separator: " ")
    }
}

/// How a block turns into prompt text.
enum NoteInsertMode: Equatable {
    /// The value alone — a URL, a username, a snippet body.
    case value
    /// "Label: value" — for fields, so the agent knows what the value is.
    case labelled
}

struct ChecklistItem: Identifiable, Codable, Equatable {
    let id: UUID
    var text: String
    var done: Bool

    init(id: UUID = UUID(), text: String, done: Bool = false) {
        self.id = id
        self.text = text
        self.done = done
    }
}

/// One piece of a note.
struct NoteBlock: Identifiable, Codable, Equatable {
    enum Kind: Equatable {
        /// Free text.
        case text(String)
        /// A labelled value: "API base" → "https://staging…".
        case field(label: String, value: String, monospaced: Bool)
        case link(title: String, url: String)
        /// A prompt-ready chunk of text.
        case snippet(label: String, body: String)
        case checklist([ChecklistItem])

        /// The discriminator written to disk and returned over MCP.
        var typeName: String {
            switch self {
            case .text: "text"
            case .field: "field"
            case .link: "link"
            case .snippet: "snippet"
            case .checklist: "checklist"
            }
        }
    }

    let id: UUID
    var kind: Kind
    /// Whether agents may read this block over MCP. The user always sees it.
    var agentVisible: Bool

    init(id: UUID = UUID(), kind: Kind, agentVisible: Bool = true) {
        self.id = id
        self.kind = kind
        self.agentVisible = agentVisible
    }

    /// A short name for the block in lists: the field label, link title, …
    var label: String {
        switch kind {
        case .text(let text):
            return text.split(separator: "\n").first.map(String.init) ?? ""
        case .field(let label, _, _): return label
        case .link(let title, let url): return title.isEmpty ? url : title
        case .snippet(let label, _): return label
        case .checklist(let items):
            let done = items.filter(\.done).count
            return String(localized: "Checklist \(done)/\(items.count)")
        }
    }

    /// The text this block puts into a prompt.
    func insertableText(mode: NoteInsertMode) -> String {
        switch kind {
        case .text(let text):
            return text
        case .field(let label, let value, _):
            if mode == .labelled, !label.isEmpty { return "\(label): \(value)" }
            return value
        case .link(let title, let url):
            if mode == .labelled, !title.isEmpty, title != url { return "\(title): \(url)" }
            return url
        case .snippet(_, let body):
            return body
        case .checklist(let items):
            return items
                .map { "- [\($0.done ? "x" : " ")] \($0.text)" }
                .joined(separator: "\n")
        }
    }

    /// Everything about this block a search should match.
    var searchableText: String {
        switch kind {
        case .text(let text): return text
        case .field(let label, let value, _): return "\(label) \(value)"
        case .link(let title, let url): return "\(title) \(url)"
        case .snippet(let label, let body): return "\(label) \(body)"
        case .checklist(let items): return items.map(\.text).joined(separator: " ")
        }
    }

    // MARK: Codable — flat, with a `type` discriminator

    private enum CodingKeys: String, CodingKey {
        case id, type, agentVisible, text, label, value, monospaced, title, url, body, items
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        agentVisible = try c.decodeIfPresent(Bool.self, forKey: .agentVisible) ?? true
        let type = try c.decode(String.self, forKey: .type)
        func string(_ key: CodingKeys) throws -> String {
            try c.decodeIfPresent(String.self, forKey: key) ?? ""
        }
        switch type {
        case "text":
            kind = .text(try string(.text))
        case "field":
            kind = .field(
                label: try string(.label),
                value: try string(.value),
                monospaced: try c.decodeIfPresent(Bool.self, forKey: .monospaced) ?? false
            )
        case "link":
            kind = .link(title: try string(.title), url: try string(.url))
        case "snippet":
            kind = .snippet(label: try string(.label), body: try string(.body))
        case "checklist":
            kind = .checklist(try c.decodeIfPresent([ChecklistItem].self, forKey: .items) ?? [])
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: c, debugDescription: "Unknown note block type \(type)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind.typeName, forKey: .type)
        try c.encode(agentVisible, forKey: .agentVisible)
        switch kind {
        case .text(let text):
            try c.encode(text, forKey: .text)
        case .field(let label, let value, let monospaced):
            try c.encode(label, forKey: .label)
            try c.encode(value, forKey: .value)
            try c.encode(monospaced, forKey: .monospaced)
        case .link(let title, let url):
            try c.encode(title, forKey: .title)
            try c.encode(url, forKey: .url)
        case .snippet(let label, let body):
            try c.encode(label, forKey: .label)
            try c.encode(body, forKey: .body)
        case .checklist(let items):
            try c.encode(items, forKey: .items)
        }
    }
}
