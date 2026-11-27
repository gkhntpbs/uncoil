import XCTest
@testable import Uncoil

/// A terminal whose screen the test writes, on a clock that only moves when
/// the probe waits.
///
/// A read that does not find what it is waiting for jumps the clock to its
/// deadline, so how long a script *would* have taken is measured without it
/// taking that long.
private final class ScriptedTerminal: ProbeTerminal {
    private(set) var output: String
    private(set) var writes: [String] = []
    private(set) var now = Date(timeIntervalSince1970: 0)
    /// What the CLI draws in answer to a keystroke, given how many times that
    /// exact keystroke has been sent so far (1-based).
    var respond: (_ text: String, _ count: Int) -> String?

    init(initial: String, respond: @escaping (_ text: String, _ count: Int) -> String?) {
        self.output = initial
        self.respond = respond
    }

    var elapsed: TimeInterval { now.timeIntervalSince1970 }
    /// Screen still being drawn: each read that wants more gets the next
    /// piece before the clock moves.
    var drawsLater: [String] = []

    func read(until isDone: (String) -> Bool, deadline: Date) -> Bool {
        if isDone(output) { return true }
        if !drawsLater.isEmpty {
            output += drawsLater.removeFirst()
            if isDone(output) { return true }
        }
        if deadline > now { now = deadline }
        return false
    }

    func write(_ text: String) {
        writes.append(text)
        let count = writes.filter { $0 == text }.count
        if let drawn = respond(text, count) { output += drawn }
    }
}

final class ClaudeUsageProbeScriptTests: XCTestCase {
    private func converse(
        _ terminal: ScriptedTerminal,
        audit: ProbeDirectoryAudit.Result = .pristine
    ) throws -> String {
        try ClaudeUsageProbe.converse(
            on: terminal,
            timeout: 25,
            quietPeriod: 1.2,
            auditFolder: { audit },
            now: { terminal.now }
        )
    }

    private func assertTrustRequired(_ expression: @autoclosure () throws -> String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try expression(), file: file, line: line) { error in
            XCTAssertEqual((error as? UsageFetchError)?.kind, .workspaceTrustRequired, file: file, line: line)
        }
    }

    func testAnswersTheTrustQuestionThenReadsThePanel() throws {
        let terminal = ScriptedTerminal(initial: TrustScreens.current) { text, _ in
            switch text {
            case "\r": TrustScreens.promptReady
            case "/usage\r": TrustScreens.panel
            default: nil
            }
        }
        let output = try converse(terminal)
        XCTAssertEqual(terminal.writes.first, "\r")
        XCTAssertEqual(terminal.writes.filter { $0 == "\r" }.count, 1)
        XCTAssertTrue(ClaudeUsagePanelParser.panelIsPresent(output))
        XCTAssertEqual(ClaudeUsagePanelParser.parse(output).session?.usedPercent, 23)
        XCTAssertLessThan(terminal.elapsed, ClaudeUsageProbe.firstScreenTimeout)
    }

    /// A dialog that has only just opened can drop the first Return.
    func testRetriesWhenTheFirstAnswerIsRefused() throws {
        let terminal = ScriptedTerminal(initial: TrustScreens.current) { text, count in
            switch (text, count) {
            case ("\r", 1): nil
            case ("\r", _): TrustScreens.promptReady
            case ("/usage\r", _): TrustScreens.panel
            default: nil
            }
        }
        let output = try converse(terminal)
        XCTAssertEqual(terminal.writes.filter { $0 == "\r" }.count, 2)
        XCTAssertTrue(ClaudeUsagePanelParser.panelIsPresent(output))
    }

    func testGivesUpWhenTheAnswerIsNeverAccepted() {
        let terminal = ScriptedTerminal(initial: TrustScreens.current) { text, _ in
            text == "\r" ? TrustScreens.current : nil
        }
        assertTrustRequired(try converse(terminal))
        XCTAssertEqual(terminal.writes.filter { $0 == "\r" }.count, 2)
        XCTAssertFalse(terminal.writes.contains("/usage\r"))
    }

    func testRefusesWhenTheFolderIsNotPristine() {
        let terminal = ScriptedTerminal(initial: TrustScreens.current) { _, _ in TrustScreens.promptReady }
        assertTrustRequired(try converse(terminal, audit: .notPristine("CLAUDE.md found")))
        XCTAssertTrue(terminal.writes.isEmpty, "no key may be pressed: \(terminal.writes)")
    }

    func testRefusesWhenTheFocusedOptionCannotBeDetermined() {
        let terminal = ScriptedTerminal(initial: TrustScreens.unfocused) { _, _ in TrustScreens.promptReady }
        assertTrustRequired(try converse(terminal))
        XCTAssertTrue(terminal.writes.isEmpty, "no key may be pressed: \(terminal.writes)")
    }

    func testMovesToYesBeforeAnswering() throws {
        let terminal = ScriptedTerminal(initial: TrustScreens.currentNoFocused) { text, _ in
            switch text {
            case "\u{1b}[A": TrustScreens.cursorMoved
            case "\r": TrustScreens.promptReady
            case "/usage\r": TrustScreens.panel
            default: nil
            }
        }
        _ = try converse(terminal)
        XCTAssertEqual(Array(terminal.writes.prefix(2)), ["\u{1b}[A", "\r"])
    }

    /// The order Claude Code 2.1.332 actually draws: "No, exit" first and
    /// focused. One Down, confirmed by the cursor-only redraw, then Return.
    func testMovesDownWhenNoIsListedFirst() throws {
        let terminal = ScriptedTerminal(initial: TrustScreens.noFirst) { text, _ in
            switch text {
            case "\u{1b}[B": TrustScreens.cursorMoved
            case "\r": TrustScreens.promptReady
            case "/usage\r": TrustScreens.panel
            default: nil
            }
        }
        let output = try converse(terminal)
        XCTAssertEqual(Array(terminal.writes.prefix(2)), ["\u{1b}[B", "\r"])
        XCTAssertTrue(ClaudeUsagePanelParser.panelIsPresent(output))
    }

    /// The CLI's own warning about configuration the folder would load wins
    /// over everything: no key is pressed, not even the cursor move to "Yes".
    func testRefusesWhenTheDialogCarriesAWarning() {
        let terminal = ScriptedTerminal(initial: TrustScreens.warning) { _, _ in TrustScreens.promptReady }
        assertTrustRequired(try converse(terminal))
        XCTAssertTrue(terminal.writes.isEmpty, "no key may be pressed: \(terminal.writes)")
    }

    /// Caught live: the dialog is recognisable from its first lines, before
    /// its options, cursor and warning are drawn. The probe waits for the
    /// rest instead of judging half a dialog.
    func testWaitsForTheDialogToFinishDrawing() throws {
        let terminal = ScriptedTerminal(initial: "Accessing workspace:\nQuick safety check: Is this a project you created or one you trust?\n") { text, _ in
            switch text {
            case "\r": TrustScreens.promptReady
            case "/usage\r": TrustScreens.panel
            default: nil
            }
        }
        // The rest of the dialog arrives on the next read.
        terminal.drawsLater = ["❯ Yes, I trust this folder\n  No, exit\n"]
        _ = try converse(terminal)
        XCTAssertEqual(terminal.writes.first, "\r")
    }

    func testDoesNotAnswerNoWhenTheCursorWillNotMove() {
        let terminal = ScriptedTerminal(initial: TrustScreens.currentNoFocused) { _, _ in nil }
        assertTrustRequired(try converse(terminal))
        XCTAssertFalse(terminal.writes.contains("\r"))
    }

    /// The six seconds the first read used to cost on every probe are spent
    /// only when nothing recognisable appears.
    func testNoSixSecondWaitWhenThePromptIsAlreadyThere() throws {
        let terminal = ScriptedTerminal(initial: TrustScreens.promptReady) { text, _ in
            text == "/usage\r" ? TrustScreens.panel : nil
        }
        let output = try converse(terminal)
        XCTAssertEqual(terminal.writes.first, "/usage\r")
        XCTAssertFalse(terminal.writes.contains("\r"))
        XCTAssertTrue(ClaudeUsagePanelParser.panelIsPresent(output))
        XCTAssertLessThan(terminal.elapsed, ClaudeUsageProbe.firstScreenTimeout)
    }

    /// A trust question that shows up after the first read is reported as
    /// what it is, not answered blind and not mistaken for a broken panel.
    func testALateTrustQuestionIsReportedNotAnswered() {
        let terminal = ScriptedTerminal(initial: "") { text, _ in
            text == "/usage\r" ? TrustScreens.current : nil
        }
        assertTrustRequired(try converse(terminal))
        XCTAssertFalse(terminal.writes.contains("\r"))
    }
}
