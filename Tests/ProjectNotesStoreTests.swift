import XCTest
@testable import Uncoil

@MainActor
final class ProjectNotesStoreTests: XCTestCase {
    private var directory: URL!
    private let projectID = UUID()

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore() -> ProjectNotesStore {
        ProjectNotesStore(projectID: projectID, dataDirectory: directory, saveDelay: .zero)
    }

    private func sampleBlocks() -> [NoteBlock] {
        [
            NoteBlock(kind: .text("Staging is reset every night.")),
            NoteBlock(kind: .field(label: "API base", value: "https://staging.example.com", monospaced: true)),
            NoteBlock(kind: .link(title: "Figma", url: "https://figma.com/file/abc")),
            NoteBlock(kind: .snippet(label: "Review", body: "Review this diff for races.")),
            NoteBlock(kind: .checklist([
                ChecklistItem(text: "Bump version", done: true),
                ChecklistItem(text: "Tag"),
            ])),
        ]
    }

    func testRoundTripKeepsEveryBlockKind() throws {
        let store = makeStore()
        let note = try store.create(title: "Staging", blocks: sampleBlocks())
        store.flush()

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.notes.count, 1)
        XCTAssertEqual(reloaded.note(id: note.id)?.blocks, note.blocks)
        XCTAssertEqual(reloaded.note(id: note.id)?.title, "Staging")
    }

    func testUnknownBlockKindIsKeptAndWrittenBack() throws {
        let store = makeStore()
        let note = try store.create(title: "Mixed", blocks: [NoteBlock(kind: .text("hello"))])
        store.flush()

        // Splice a block of a kind a future build might write.
        var json = try XCTUnwrap(String(data: Data(contentsOf: store.fileURL), encoding: .utf8))
        json = json.replacingOccurrences(
            of: "\"blocks\" : [",
            with: "\"blocks\" : [{\"id\":\"\(UUID().uuidString)\",\"type\":\"drawing\",\"strokes\":3},"
        )
        try Data(json.utf8).write(to: store.fileURL)

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.note(id: note.id)?.blocks.count, 1, "the known block still loads")
        var edited = try XCTUnwrap(reloaded.note(id: note.id))
        edited.title = "Mixed (edited)"
        try reloaded.update(edited)
        reloaded.flush()

        let written = try XCTUnwrap(String(data: Data(contentsOf: store.fileURL), encoding: .utf8))
        XCTAssertTrue(written.contains("\"drawing\""), "the unknown block survives a save")
        XCTAssertTrue(written.contains("Mixed (edited)"))
    }

    func testCorruptFileIsNeverOverwritten() throws {
        try FileManager.default.createDirectory(
            at: ProjectNotesStore.fileURL(projectID: projectID, dataDirectory: directory)
                .deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let url = ProjectNotesStore.fileURL(projectID: projectID, dataDirectory: directory)
        try Data("{ not json".utf8).write(to: url)

        let store = makeStore()
        XCTAssertTrue(store.isReadOnly)
        try store.create(title: "New")
        store.flush()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "{ not json")
    }

    func testPinnedNotesComeFirstThenUserOrder() throws {
        let store = makeStore()
        let a = try store.create(title: "A")
        let b = try store.create(title: "B")
        let c = try store.create(title: "C")
        XCTAssertEqual(store.notes.map(\.id), [a.id, b.id, c.id])

        store.togglePin(id: c.id)
        XCTAssertEqual(store.notes.map(\.id), [c.id, a.id, b.id])

        store.move(fromOffsets: IndexSet(integer: 2), toOffset: 1)
        XCTAssertEqual(store.notes.map(\.title), ["C", "B", "A"])
    }

    func testSearchFindsAFieldValueAndReturnsItsBlock() throws {
        let store = makeStore()
        let note = try store.create(title: "Environments", blocks: sampleBlocks())
        let hits = store.search("staging.example")
        let field = note.blocks[1]
        XCTAssertEqual(hits.first?.noteID, note.id)
        XCTAssertEqual(hits.first?.blockID, field.id)
    }

    func testSearchMatchesTags() throws {
        let store = makeStore()
        var note = try store.create(title: "Accounts")
        note.tags = ["qa"]
        try store.update(note)
        _ = try store.create(title: "Unrelated")
        XCTAssertEqual(store.search("#qa").map(\.noteID), [note.id])
    }

    func testEmptyQueryReturnsEveryNoteInOrder() throws {
        let store = makeStore()
        let a = try store.create(title: "A")
        let b = try store.create(title: "B")
        XCTAssertEqual(store.search("").map(\.noteID), [a.id, b.id])
        XCTAssertTrue(store.search("").allSatisfy { $0.blockID == nil })
    }

    func testInsertableTextPerKind() {
        let blocks = sampleBlocks()
        XCTAssertEqual(blocks[0].insertableText(mode: .value), "Staging is reset every night.")
        XCTAssertEqual(blocks[1].insertableText(mode: .value), "https://staging.example.com")
        XCTAssertEqual(blocks[1].insertableText(mode: .labelled), "API base: https://staging.example.com")
        XCTAssertEqual(blocks[2].insertableText(mode: .value), "https://figma.com/file/abc")
        XCTAssertEqual(blocks[2].insertableText(mode: .labelled), "Figma: https://figma.com/file/abc")
        XCTAssertEqual(blocks[3].insertableText(mode: .labelled), "Review this diff for races.")
        XCTAssertEqual(blocks[4].insertableText(mode: .value), "- [x] Bump version\n- [ ] Tag")

        let note = ProjectNote(title: "All", blocks: [blocks[0], blocks[1]])
        XCTAssertEqual(
            note.insertableText,
            "Staging is reset every night.\n\nAPI base: https://staging.example.com"
        )
    }

    func testLimitsAreEnforced() throws {
        let store = makeStore()
        let long = NoteBlock(kind: .text(String(repeating: "x", count: ProjectNotesStore.noteCharacterLimit + 1)))
        XCTAssertThrowsError(try store.create(title: "Huge", blocks: [long])) { error in
            XCTAssertEqual(error as? ProjectNotesStore.EditError, .noteTooLong)
        }
        var note = try store.create(title: "Small")
        note.blocks = [long]
        XCTAssertThrowsError(try store.update(note))
    }

    func testDeleteRemovesTheNote() throws {
        let store = makeStore()
        let note = try store.create(title: "Gone")
        store.delete(id: note.id)
        store.flush()
        XCTAssertTrue(makeStore().notes.isEmpty)
    }
}
