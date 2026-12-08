import Foundation

/// One search result in a project's notes: a whole note, or one block of it.
struct NoteHit: Equatable, Identifiable {
    let noteID: UUID
    let blockID: UUID?
    let score: Int

    var id: String { "\(noteID.uuidString)/\(blockID?.uuidString ?? "-")" }
}

/// A project's notes, held in memory and written beside the project's other
/// Uncoil state under Application Support:
/// `projects/<projectID>/notes/notes.json`.
///
/// Notes are never written into the repository: they can hold private context
/// the user would not commit.
@MainActor
final class ProjectNotesStore: ObservableObject {
    /// Per-note limits, so one runaway paste can't make every save slow.
    static let noteCharacterLimit = 20_000
    static let noteLimit = 200

    @Published private(set) var document = ProjectNotesDocument()

    let projectID: UUID
    let fileURL: URL
    private var pendingSave: Task<Void, Never>?
    /// Set when the file on disk could not be read (corrupt, or written by a
    /// newer build): edits stay in memory and are never saved over it.
    private(set) var isReadOnly = false
    private let saveDelay: Duration

    // MARK: - Shared instances

    private static var cache: [UUID: ProjectNotesStore] = [:]

    /// The live store for a project, created on first use and then kept, so the
    /// project page, the session picker and the MCP handler see one copy.
    static func shared(for projectID: UUID) -> ProjectNotesStore {
        if let existing = cache[projectID] { return existing }
        let store = ProjectNotesStore(projectID: projectID)
        cache[projectID] = store
        return store
    }

    static func forget(projectID: UUID) {
        cache[projectID]?.flush()
        cache[projectID] = nil
    }

    /// Replaces the shared store for a project — fixtures and tests.
    static func install(_ store: ProjectNotesStore) {
        cache[store.projectID] = store
    }

    init(projectID: UUID, dataDirectory: URL? = nil, saveDelay: Duration = .milliseconds(500)) {
        self.projectID = projectID
        self.saveDelay = saveDelay
        fileURL = Self.fileURL(projectID: projectID, dataDirectory: dataDirectory)
        load()
    }

    nonisolated static func fileURL(projectID: UUID, dataDirectory: URL? = nil) -> URL {
        (dataDirectory ?? ProjectStore.defaultDirectory())
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(projectID.uuidString, isDirectory: true)
            .appendingPathComponent("notes", isDirectory: true)
            .appendingPathComponent("notes.json")
    }

    // MARK: - Reading

    /// Notes in display order: pinned first, then by the user's order.
    var notes: [ProjectNote] {
        document.notes.elements.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
            return lhs.createdAt < rhs.createdAt
        }
    }

    func note(id: UUID) -> ProjectNote? {
        document.notes.elements.first { $0.id == id }
    }

    /// Fuzzy search over titles, tags and every block. A note whose title
    /// matches comes back as a whole; a block that matches comes back on its
    /// own, so the picker can insert exactly that field.
    func search(_ query: String) -> [NoteHit] {
        Self.search(query, in: notes)
    }

    nonisolated static func search(_ query: String, in notes: [ProjectNote]) -> [NoteHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var hits: [NoteHit] = []
        for note in notes {
            if trimmed.isEmpty {
                hits.append(NoteHit(noteID: note.id, blockID: nil, score: 0))
                continue
            }
            if let score = FuzzyScore.score(query: trimmed, candidate: note.searchableTitle) {
                hits.append(NoteHit(noteID: note.id, blockID: nil, score: score + 5))
            }
            for block in note.blocks {
                let candidate = block.searchableText
                if let score = FuzzyScore.score(query: trimmed, candidate: candidate) {
                    hits.append(NoteHit(noteID: note.id, blockID: block.id, score: score))
                }
            }
        }
        guard !trimmed.isEmpty else { return hits }
        return hits.enumerated()
            .sorted { lhs, rhs in
                lhs.element.score != rhs.element.score
                    ? lhs.element.score > rhs.element.score
                    : lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    // MARK: - Editing

    enum EditError: Error, Equatable {
        case tooManyNotes
        case noteTooLong
    }

    @discardableResult
    func create(title: String = "", blocks: [NoteBlock] = [], now: Date = .now) throws -> ProjectNote {
        guard document.notes.elements.count < Self.noteLimit else { throw EditError.tooManyNotes }
        let lastIndex = document.notes.elements.map(\.sortIndex).max() ?? 0
        let note = ProjectNote(
            title: title, sortIndex: lastIndex + 1, blocks: blocks,
            createdAt: now, updatedAt: now
        )
        guard Self.characterCount(note) <= Self.noteCharacterLimit else { throw EditError.noteTooLong }
        document.notes.elements.append(note)
        scheduleSave()
        return note
    }

    /// Writes an edited note back. Refuses a note longer than the limit, so the
    /// editor can tell the user instead of silently truncating.
    func update(_ note: ProjectNote, now: Date = .now) throws {
        guard let index = document.notes.elements.firstIndex(where: { $0.id == note.id }) else { return }
        guard Self.characterCount(note) <= Self.noteCharacterLimit else { throw EditError.noteTooLong }
        guard document.notes.elements[index] != note else { return }
        var updated = note
        updated.updatedAt = now
        document.notes.elements[index] = updated
        scheduleSave()
    }

    func delete(id: UUID) {
        document.notes.elements.removeAll { $0.id == id }
        scheduleSave()
    }

    func togglePin(id: UUID) {
        guard let index = document.notes.elements.firstIndex(where: { $0.id == id }) else { return }
        document.notes.elements[index].isPinned.toggle()
        scheduleSave()
    }

    /// Moves notes within the displayed order, renumbering so the order sticks.
    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var ordered = notes
        ordered.move(fromOffsets: source, toOffset: destination)
        for (position, note) in ordered.enumerated() {
            if let index = document.notes.elements.firstIndex(where: { $0.id == note.id }) {
                document.notes.elements[index].sortIndex = Double(position + 1)
            }
        }
        scheduleSave()
    }

    nonisolated static func characterCount(_ note: ProjectNote) -> Int {
        note.title.count + note.blocks.reduce(0) { $0 + $1.searchableText.count }
    }

    // MARK: - Persistence

    private func scheduleSave() {
        pendingSave?.cancel()
        let delay = saveDelay
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes now, cancelling any pending debounced save.
    func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard !isReadOnly else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(document) else { return }
        AtomicFile.write(data, to: fileURL)
    }

    private func load() {
        guard let data = FileManager.default.contents(atPath: fileURL.path) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(ProjectNotesDocument.self, from: data),
           decoded.version <= ProjectNotesDocument.currentVersion {
            document = decoded
        } else {
            isReadOnly = true
        }
    }
}
