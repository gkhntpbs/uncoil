import XCTest
@testable import Uncoil

final class NotesPickerModelTests: XCTestCase {
    private let field = NoteBlock(kind: .field(label: "API base", value: "https://staging.example.com", monospaced: true))
    private let user = NoteBlock(kind: .field(label: "Admin user", value: "qa-admin", monospaced: true))
    private let empty = NoteBlock(kind: .field(label: "Empty", value: "", monospaced: false))
    private let snippet = NoteBlock(kind: .snippet(label: "Review", body: "Review this diff."))
    private let hidden = NoteBlock(kind: .text("Internal only"), agentVisible: false)

    private lazy var staging = ProjectNote(title: "Staging", isPinned: true, blocks: [field, user, empty])
    private lazy var prompts = ProjectNote(title: "Prompts", blocks: [snippet, hidden])

    private func model(_ query: String = "") -> NotesPickerModel {
        NotesPickerModel(notes: [staging, prompts], query: query)
    }

    func testEmptyQueryListsEachNoteThenItsNonEmptyBlocks() {
        let rows = model().rows
        XCTAssertEqual(rows.map(\.label), ["Staging", "API base", "Admin user", "Prompts", "Review", "Internal only"])
        XCTAssertTrue(rows[0].isWholeNote)
        XCTAssertFalse(rows.contains { $0.blockID == empty.id }, "a block with nothing to insert is not offered")
    }

    func testHiddenFromAgentsBlocksStillShowForTheUser() {
        XCTAssertTrue(model().rows.contains { $0.blockID == hidden.id })
    }

    func testQueryRanksTheMatchingFieldFirst() {
        let rows = model("qa-adm").rows
        XCTAssertEqual(rows.first?.blockID, user.id)
        XCTAssertEqual(rows.first?.noteTitle, "Staging")
    }

    func testMovementWrapsBothWays() {
        var picker = model()
        let count = picker.rows.count
        picker.move(by: -1)
        XCTAssertEqual(picker.selection, count - 1)
        picker.move(by: 1)
        XCTAssertEqual(picker.selection, 0)
        picker.move(by: 2)
        XCTAssertEqual(picker.selectedRow?.label, "Admin user")
    }

    func testTypingResetsTheSelection() {
        var picker = model()
        picker.move(by: 3)
        picker.query = "review"
        XCTAssertEqual(picker.selection, 0)
        XCTAssertEqual(picker.selectedRow?.blockID, snippet.id)
    }

    func testInsertedTextPerMode() {
        var picker = model()
        picker.move(by: 1)
        XCTAssertEqual(picker.text(mode: .value), "https://staging.example.com")
        XCTAssertEqual(picker.text(mode: .labelled), "API base: https://staging.example.com")
        picker.move(by: -1)
        XCTAssertEqual(picker.text(mode: .value), "API base: https://staging.example.com\n\nAdmin user: qa-admin",
                       "the whole note inserts every non-empty block, labelled")
    }

    func testNoMatchesSelectsNothing() {
        let picker = model("zzzz")
        XCTAssertTrue(picker.rows.isEmpty)
        XCTAssertNil(picker.selectedRow)
        XCTAssertNil(picker.text(mode: .value))
    }

    // MARK: - Vault rows

    private func vaultModel(_ query: String = "") -> (NotesPickerModel, VaultItem) {
        let password = VaultField(label: "Password", kind: .password)
        let item = VaultItem(title: "Staging admin", username: "qa-admin", fields: [password])
        return (NotesPickerModel(notes: [prompts], vaultItems: [item], query: query), item)
    }

    func testVaultRowsComeLastAndNeverCarryAValue() {
        let (picker, item) = vaultModel()
        let rows = picker.rows
        let vaultRows = rows.filter { $0.vault != nil }
        XCTAssertEqual(vaultRows.map(\.label), ["Username", "Password"])
        XCTAssertEqual(rows.suffix(2).map(\.id), vaultRows.map(\.id), "vault rows follow the notes")
        let secret = vaultRows[1]
        XCTAssertTrue(secret.isSecret)
        XCTAssertNil(picker.text(for: secret, mode: .value), "the model never holds a secret")
        XCTAssertEqual(picker.text(for: vaultRows[0], mode: .value), item.username)
        XCTAssertFalse(vaultRows[0].isSecret, "the username is not secret")
    }

    func testVaultRowsAreSearchable() {
        let (picker, _) = vaultModel("staging pass")
        XCTAssertEqual(picker.rows.first?.label, "Password")
        XCTAssertTrue(picker.rows.first?.isSecret == true)
    }
}
