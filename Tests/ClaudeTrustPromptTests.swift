import XCTest
@testable import Uncoil

/// Screens the trust recogniser is checked against.
///
/// Written the way the CLI draws them — cursor moves rather than spaces,
/// `\r` and cursor-down rather than newlines — because a fixture made of
/// plain text would pass while the real screen did not.
enum TrustScreens {
    /// Claude Code 2.1.x, "Yes" focused.
    static let current = """
    \u{001B}[?25l\u{001B}[2J\u{001B}[H╭──────────────────────────────╮\r\u{001B}[1B\
    │\u{001B}[1CAccessing\u{001B}[12Gworkspace:\r\u{001B}[2B\
    │\u{001B}[1C/Users/someone/Library/Application\u{001B}[1CSupport/Uncoil/usage-probe\r\u{001B}[2B\
    │\u{001B}[1CQuick\u{001B}[1Csafety\u{001B}[1Ccheck:\u{001B}[1CIs\u{001B}[1Cthis\u{001B}[1Ca\u{001B}[1Cproject\u{001B}[1Cyou\u{001B}[1Ccreated\u{001B}[1Cor\u{001B}[1Cone\u{001B}[1Cyou\u{001B}[1Ctrust?\r\u{001B}[2B\
    │\u{001B}[1C❯\u{001B}[1CYes,\u{001B}[1CI\u{001B}[1Ctrust\u{001B}[1Cthis\u{001B}[1Cfolder\r\u{001B}[1B\
    │\u{001B}[3CNo,\u{001B}[1Cexit\r\u{001B}[2B\
    \u{001B}[1CEnter\u{001B}[1Cto\u{001B}[1Cconfirm\u{001B}[1C·\u{001B}[1CEsc\u{001B}[1Cto\u{001B}[1Ccancel
    """

    /// The same dialog with the cursor moved to "No, exit".
    static let currentNoFocused = """
    Accessing workspace:
    Quick safety check: Is this a project you created or one you trust?
      Yes, I trust this folder
    ❯ No, exit
    """

    /// Numbered options, as some builds draw them.
    static let numbered = """
    Quick safety check: Is this a project you created or one you trust?
    ❯ 1. Yes, I trust this folder
      2. No, exit
    """

    /// The wording before 2.1.
    static let legacy = """
    Do you trust the files in this folder?
    /Users/someone/Library/Application Support/Uncoil/usage-probe
    > 1. Yes, proceed
      2. No, exit
    """

    /// Claude Code 2.1.332 when a folder above holds pre-approved permissions
    /// (captured in a sandboxed config, paths shortened): a warning, and
    /// "No, exit" listed first and focused.
    static let warning = """
    Accessing workspace:
    /Volumes/Disk/work/usage-probe
    Quick safety check: Is this a project you created or one you trust? (Like your
    own code, a well-known open source project, or work from your team). If not,
    take a moment to review what's in this folder first.
    Claude Code'll be able to read, edit, and execute files here.
    ⚠ This folder pre-approves 1 tool permission in .claude/settings.local.json:
    mcp__example__browser
    These will apply without asking. Only proceed if you trust this configuration.
    Trusting this folder loads .claude/settings.local.json.
    Security guide
    ❯ No, exit
      Yes, I trust this folder
    Enter to confirm · Esc to cancel
    """

    /// Claude Code 2.1.332's clean dialog, as captured in a sandboxed config:
    /// "No, exit" listed first and focused, no warning.
    static let noFirst = """
    Accessing workspace:
    /Volumes/Disk/usage-probe
    Quick safety check: Is this a project you created or one you trust? (Like your
    own code, a well-known open source project, or work from your team). If not,
    take a moment to review what's in this folder first.
    Claude Code'll be able to read, edit, and execute files here.
    Security guide
    ❯ No, exit
      Yes, I trust this folder
    Enter to confirm · Esc to cancel
    """

    /// What the CLI sends for an arrow key: the cursor glyph moved with
    /// cursor escapes, no option text (captured byte for byte).
    static let cursorMoved = "\u{001B}[1D\u{001B}[4B\r\u{001B}[1C\u{001B}[4A \r\u{001B}[1C\u{001B}[1B❯\r\r\n\r\n\r\n\u{001B}[1C\u{001B}[3A"

    /// The dialog with no cursor drawn at all.
    static let unfocused = """
    Accessing workspace:
    Quick safety check: Is this a project you created or one you trust?
      Yes, I trust this folder
      No, exit
    """

    /// Claude Code's input prompt, ready for a command.
    static let promptReady = """
    \u{001B}[2J╭───────────────────────────╮\r\u{001B}[1B\
    │ ✻ Welcome to Claude Code!  │\r\u{001B}[1B\
    ╰───────────────────────────╯\r\u{001B}[2B\
    >\u{001B}[1CTry\u{001B}[1C"refactor this file"\r\u{001B}[2B\
    \u{001B}[2C?\u{001B}[1Cfor\u{001B}[1Cshortcuts
    """

    /// The usage panel itself.
    static let panel = """
    \u{001B}[3C\u{001B}[2BCurrent\u{001B}[12Gsession\r\u{001B}[3C\u{001B}[1B\
    ███████████▌\u{001B}[55G23%\u{001B}[59Gused\r\u{001B}[3C\u{001B}[2B\
    Current\u{001B}[12Gweek\u{001B}[17G(all\u{001B}[22Gmodels)\r\u{001B}[3C\u{001B}[1B\
    ██████▌\u{001B}[55G13%\u{001B}[59Gused
    """
}

final class ClaudeTrustPromptTests: XCTestCase {
    func testCurrentWordingIsRecognisedWithYesFocused() throws {
        let detection = try XCTUnwrap(ClaudeTrustPrompt.detect(TrustScreens.current))
        XCTAssertEqual(detection.focused, .affirmative)
        XCTAssertTrue(detection.affirmativeIsFocused)
        // The compatibility wrapper says the same.
        XCTAssertTrue(ClaudeUsageProbe.asksForTrust(TrustScreens.current))
    }

    func testLegacyWordingIsRecognised() throws {
        let detection = try XCTUnwrap(ClaudeTrustPrompt.detect(TrustScreens.legacy))
        XCTAssertEqual(detection.focused, .affirmative)
    }

    func testNumberedOptionsAreParsed() throws {
        XCTAssertEqual(try XCTUnwrap(ClaudeTrustPrompt.detect(TrustScreens.numbered)).focused, .affirmative)
    }

    func testTheFocusedOptionIsRead() throws {
        let detection = try XCTUnwrap(ClaudeTrustPrompt.detect(TrustScreens.currentNoFocused))
        XCTAssertEqual(detection.focused, .negative)
        XCTAssertFalse(detection.affirmativeIsFocused)
    }

    /// The last cursor wins: the screen holds every frame the TUI drew.
    func testTheLastDrawnCursorWins() throws {
        let screen = TrustScreens.currentNoFocused + "\n" + TrustScreens.current
        XCTAssertEqual(try XCTUnwrap(ClaudeTrustPrompt.detect(screen)).focused, .affirmative)
    }

    func testTheOptionOrderIsRead() throws {
        let noFirst = try XCTUnwrap(ClaudeTrustPrompt.detect(TrustScreens.noFirst))
        XCTAssertEqual(noFirst.options, [.negative, .affirmative])
        XCTAssertEqual(noFirst.focused, .negative)
        XCTAssertFalse(noFirst.carriesWarning)
        XCTAssertEqual(noFirst.stepsToAffirmative, 1)

        let yesFirst = try XCTUnwrap(ClaudeTrustPrompt.detect(TrustScreens.currentNoFocused))
        XCTAssertEqual(yesFirst.options, [.affirmative, .negative])
        XCTAssertEqual(yesFirst.stepsToAffirmative, -1)
        XCTAssertEqual(try XCTUnwrap(ClaudeTrustPrompt.detect(TrustScreens.current)).stepsToAffirmative, 0)
        XCTAssertNil(try XCTUnwrap(ClaudeTrustPrompt.detect(TrustScreens.unfocused)).stepsToAffirmative)
    }

    func testAWarningIsRecognised() throws {
        let detection = try XCTUnwrap(ClaudeTrustPrompt.detect(TrustScreens.warning))
        XCTAssertTrue(detection.carriesWarning)
        XCTAssertEqual(detection.focused, .negative)
        XCTAssertFalse(try XCTUnwrap(ClaudeTrustPrompt.detect(TrustScreens.current)).carriesWarning)
        XCTAssertFalse(try XCTUnwrap(ClaudeTrustPrompt.detect(TrustScreens.legacy)).carriesWarning)
    }

    func testAnUnfocusedDialogIsRecognisedButHasNoFocus() throws {
        let detection = try XCTUnwrap(ClaudeTrustPrompt.detect(TrustScreens.unfocused))
        XCTAssertNil(detection.focused)
    }

    func testTheWelcomeScreenIsNotTheTrustDialog() {
        XCTAssertNil(ClaudeTrustPrompt.detect(TrustScreens.promptReady))
        XCTAssertTrue(ClaudeTrustPrompt.promptIsReady(TrustScreens.promptReady))
    }

    func testTheUsagePanelIsNotTheTrustDialog() {
        XCTAssertNil(ClaudeTrustPrompt.detect(TrustScreens.panel))
        XCTAssertFalse(ClaudeTrustPrompt.promptIsReady(TrustScreens.panel))
    }

    /// The word "trust" in a tip or a release note must not press a key.
    func testAStrayTrustIsNotMatched() {
        let tips = [
            "Tip: only run claude in folders you trust",
            "What's new: trust settings moved to /config",
            "Do not trust everything you read",
            "Yes, proceed with the migration",
        ]
        for tip in tips {
            XCTAssertNil(ClaudeTrustPrompt.detect(tip), tip)
        }
        XCTAssertNil(ClaudeTrustPrompt.detect(""))
    }

    /// One marker alone is not enough; one marker with an answer line is.
    func testOneMarkerNeedsAnOptionLine() {
        XCTAssertNil(ClaudeTrustPrompt.detect("Accessing workspace: /tmp/somewhere"))
        XCTAssertNotNil(ClaudeTrustPrompt.detect("Accessing workspace:\n❯ No, exit"))
    }

    /// Words placed with cursor-forward escapes, a single space, or no gap at
    /// all once the escapes are gone, are all the same words.
    func testCursorForwardSpacingIsTolerated() {
        let spaced = "Quick\u{001B}[1Csafety\u{001B}[3Ccheck: Is this a project you created or one\u{001B}[5Gyou\u{001B}[2Ctrust?"
        XCTAssertNotNil(ClaudeTrustPrompt.detect(spaced + "\n❯ Yes, I trust this folder"))
        let jammed = "\u{001B}[5;3HQuicksafetycheck\u{001B}[6;3H❯Yes,Itrustthisfolder"
        XCTAssertEqual(ClaudeTrustPrompt.detect(jammed)?.focused, .affirmative)
    }

    /// Another UI language is not guessed at.
    func testOtherLanguagesAreNotRecognised() {
        let german = """
        Kurze Sicherheitsprüfung: Ist das ein Projekt, dem Sie vertrauen?
        ❯ Ja, ich vertraue diesem Ordner
          Nein, beenden
        """
        XCTAssertNil(ClaudeTrustPrompt.detect(german))
    }
}

final class ProbeDirectoryAuditTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("uncoil-audit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func probe() throws -> URL {
        let directory = root.appendingPathComponent("usage-probe", isDirectory: true)
        try ClaudeUsageProbe.prepareWorkingDirectory(directory)
        return directory
    }

    func testAFolderWithOnlyTheReadmeIsPristine() throws {
        XCTAssertEqual(ProbeDirectoryAudit.audit(try probe(), boundary: root), .pristine)
    }

    func testProjectFilesInTheFolderAreRefused() throws {
        for name in [".claude", ".mcp.json", "CLAUDE.md", ".git", "notes.txt"] {
            let directory = try probe()
            let item = directory.appendingPathComponent(name)
            FileManager.default.createFile(atPath: item.path, contents: Data())
            XCTAssertFalse(ProbeDirectoryAudit.audit(directory, boundary: root).isPristine, name)
            try FileManager.default.removeItem(at: item)
        }
    }

    func testProjectFilesInAParentAreRefused() throws {
        let directory = try probe()
        FileManager.default.createFile(atPath: root.appendingPathComponent("CLAUDE.md").path, contents: Data())
        XCTAssertFalse(ProbeDirectoryAudit.audit(directory, boundary: root).isPristine)
    }

    func testASymlinkedFolderIsRefused() throws {
        let real = try probe()
        let link = root.appendingPathComponent("linked-probe")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        XCTAssertFalse(ProbeDirectoryAudit.audit(link, boundary: root).isPristine)
    }
}
