import Foundation

/// The insert-from-notes picker's state, kept free of views so ranking,
/// keyboard movement and the inserted text can be tested directly.
///
/// Rows are flat: a note's own row (insert the whole note) followed by one row
/// per block. With a query, rows are ranked by how well they match; the
/// note's title still travels with each row so the list can show where a
/// field comes from.
struct NotesPickerModel {
    struct Row: Identifiable, Equatable {
        let noteID: UUID
        /// nil for the row that inserts the whole note.
        let blockID: UUID?
        let noteTitle: String
        let label: String
        let preview: String
        let icon: String
        /// Set for vault rows. A vault row's preview never holds a value.
        var vault: VaultRef? = nil

        var id: String {
            if let vault { return "vault/\(vault.itemID.uuidString)/\(vault.fieldID?.uuidString ?? "username")" }
            return "\(noteID.uuidString)/\(blockID?.uuidString ?? "note")"
        }
        var isWholeNote: Bool { vault == nil && blockID == nil }
        /// A row whose text has to be read from the Keychain when inserted.
        var isSecret: Bool { vault?.fieldID != nil }
    }

    /// Which vault value a row stands for: a field, or (nil) the username.
    struct VaultRef: Equatable {
        let itemID: UUID
        let fieldID: UUID?
    }

    var notes: [ProjectNote]
    /// The project's vault items — metadata only.
    var vaultItems: [VaultItem]
    var query: String = "" {
        didSet { selection = 0 }
    }
    private(set) var selection: Int = 0

    init(notes: [ProjectNote], vaultItems: [VaultItem] = [], query: String = "") {
        self.notes = notes
        self.vaultItems = vaultItems
        self.query = query
    }

    var rows: [Row] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let vault = vaultItems.flatMap(Self.rows(for:))
        if trimmed.isEmpty {
            return notes.flatMap { note in
                [Self.row(for: note)] + note.blocks.compactMap { Self.row(for: $0, in: note) }
            } + vault
        }
        let byID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        let noteRows: [Row] = ProjectNotesStore.search(trimmed, in: notes).compactMap { hit in
            guard let note = byID[hit.noteID] else { return nil }
            guard let blockID = hit.blockID else { return Self.row(for: note) }
            return note.blocks.first { $0.id == blockID }.flatMap { Self.row(for: $0, in: note) }
        }
        // Vault rows come after the notes, ranked among themselves.
        let vaultRows = vault
            .compactMap { row in
                FuzzyScore.score(query: trimmed, candidate: "\(row.noteTitle) \(row.label)").map { (row, $0) }
            }
            .enumerated()
            .sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
            .map(\.element.0)
        return noteRows + vaultRows
    }

    var selectedRow: Row? {
        let rows = rows
        guard rows.indices.contains(selection) else { return nil }
        return rows[selection]
    }

    /// Moves the selection, wrapping at both ends.
    mutating func move(by offset: Int) {
        let count = rows.count
        guard count > 0 else { selection = 0; return }
        selection = ((selection + offset) % count + count) % count
    }

    mutating func select(_ row: Row) {
        if let index = rows.firstIndex(of: row) { selection = index }
    }

    /// The text the selected row inserts.
    func text(for row: Row? = nil, mode: NoteInsertMode) -> String? {
        guard let row = row ?? selectedRow else { return nil }
        if let vault = row.vault {
            // A secret is never in the model; only the username is.
            guard vault.fieldID == nil else { return nil }
            return vaultItems.first { $0.id == vault.itemID }?.username
        }
        guard let note = notes.first(where: { $0.id == row.noteID }) else { return nil }
        guard let blockID = row.blockID else { return note.insertableText }
        return note.blocks.first { $0.id == blockID }?.insertableText(mode: mode)
    }

    // MARK: - Rows

    private static func row(for note: ProjectNote) -> Row {
        Row(
            noteID: note.id,
            blockID: nil,
            noteTitle: displayTitle(note),
            label: displayTitle(note),
            preview: note.insertableText,
            icon: note.isPinned ? "pinned" : (note.icon ?? "note")
        )
    }

    private static func row(for block: NoteBlock, in note: ProjectNote) -> Row? {
        let preview = block.insertableText(mode: .value)
        guard !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let icon: String
        switch block.kind {
        case .text: icon = "text-caption"
        case .field: icon = "forms"
        case .link: icon = "link"
        case .snippet: icon = "code"
        case .checklist: icon = "list-check"
        }
        return Row(
            noteID: note.id,
            blockID: block.id,
            noteTitle: displayTitle(note),
            label: block.label,
            preview: preview,
            icon: icon
        )
    }

    private static func rows(for item: VaultItem) -> [Row] {
        let title = item.title.isEmpty ? String(localized: "Untitled") : item.title
        var rows: [Row] = []
        if let username = item.username, !username.isEmpty {
            rows.append(Row(
                noteID: item.id, blockID: nil, noteTitle: title,
                label: String(localized: "Username"), preview: username, icon: "user",
                vault: VaultRef(itemID: item.id, fieldID: nil)
            ))
        }
        for field in item.fields {
            rows.append(Row(
                noteID: item.id, blockID: nil, noteTitle: title,
                label: field.label.isEmpty ? field.kind.title : field.label,
                preview: field.kind == .totp ? String(localized: "current code") : "••••••••",
                icon: field.kind == .totp ? "clock-hour-4" : "lock",
                vault: VaultRef(itemID: item.id, fieldID: field.id)
            ))
        }
        return rows
    }

    private static func displayTitle(_ note: ProjectNote) -> String {
        note.title.isEmpty ? String(localized: "Untitled") : note.title
    }
}
