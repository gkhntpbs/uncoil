import XCTest

/// End-to-end smoke flow against the deterministic "demo" fixture.
/// Launch args isolate all state under a temp directory — the user's real
/// projects/settings are never touched.
final class SmokeTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing", "-reset-state",
            "-fixture", "demo",
            "-route", "project",
            "-window-width", "1100", "-window-height", "720",
            "-disable-animations",
        ]
        app.launch()
        app.activate()
    }

    override func tearDown() {
        app.terminate()
    }

    func testTitlebarDoubleClickMaximizesAndRestores() {
        let window = app.windows["Uncoil"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let original = window.frame
        let titlebar = app.descendants(matching: .any)["window.titlebar"].firstMatch
        XCTAssertTrue(titlebar.waitForExistence(timeout: 5))
        titlebar.doubleClick()
        let enlarged = NSPredicate { _, _ in window.frame.width > original.width + 10 }
        expectation(for: enlarged, evaluatedWith: nil)
        waitForExpectations(timeout: 5)
        titlebar.doubleClick()
        let restored = NSPredicate { _, _ in abs(window.frame.width - original.width) < 1
            && abs(window.frame.height - original.height) < 1 }
        expectation(for: restored, evaluatedWith: nil)
        waitForExpectations(timeout: 5)
    }

    func testProjectFolderEntireRowTogglesChildren() {
        app.terminate()
        app.launchArguments += ["-project-folder-fixture"]
        app.launch()
        let folder = app.descendants(matching: .any)["sidebar.folder.Demo Folder"].firstMatch
        let project = app.descendants(matching: .any)["sidebar.project.demo-project"].firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        XCTAssertTrue(project.exists)
        folder.click()
        XCTAssertTrue(project.waitForNonExistence(timeout: 5))
        folder.click()
        XCTAssertTrue(project.waitForExistence(timeout: 5))
    }

    func testPermissionPopupKeepsItsSizeWithLongNames() {
        app.terminate()
        app.launchArguments += ["-control-plane", "-permission-fixture"]
        app.launch()
        let deny = app.buttons["permission.deny"]
        XCTAssertTrue(deny.waitForExistence(timeout: 10))
        let popup = app.descendants(matching: .any).matching(identifier: "permission.approvalWindow").firstMatch
        let size = popup.frame.size
        XCTAssertEqual(size.width, 520, accuracy: 1)
        XCTAssertEqual(size.height, 420, accuracy: 1)
        deny.click()
        app.terminate()
        app.launchArguments += ["-permission-long-fixture", "-AppleLanguages", "(tr)", "-AppleLocale", "tr_TR"]
        app.launch()
        XCTAssertTrue(deny.waitForExistence(timeout: 10))
        XCTAssertEqual(popup.frame.width, size.width, accuracy: 1)
        XCTAssertEqual(popup.frame.height, size.height, accuracy: 1)
        XCTAssertTrue(app.buttons["permission.allowOnce"].isHittable)
        XCTAssertTrue(app.buttons["permission.allowPersistent"].isHittable)
        let capture = XCTAttachment(screenshot: popup.screenshot())
        capture.name = "Permission-Turkish-long-name"
        capture.lifetime = .keepAlways
        add(capture)
        deny.click()
    }

    func testPermissionPopupDenialDismissesRequest() {
        app.terminate()
        app.launchArguments += ["-control-plane", "-permission-fixture"]
        app.launch()
        let deny = app.buttons["permission.deny"]
        XCTAssertTrue(deny.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["permission.allowOnce"].exists)
        XCTAssertTrue(app.buttons["permission.allowPersistent"].exists)
        deny.click()
        XCTAssertTrue(deny.waitForNonExistence(timeout: 5))
    }

    func testSmokeFlow_dashboard_session_and_back() {
        // 1. Launch: fixture project visible in sidebar, dashboard auto-selected.
        let projectRow = app.descendants(matching: .any)["sidebar.project.demo-project"]
        XCTAssertTrue(projectRow.waitForExistence(timeout: 10), "Fixture project missing in sidebar")

        let dashboard = app.descendants(matching: .any)["dashboard.container"]
        XCTAssertTrue(dashboard.waitForExistence(timeout: 10), "Dashboard not shown on launch")

        // 2. Fixture sessions listed on the dashboard.
        let sessionCard = app.descendants(matching: .any)["dashboard.session.terminal"]
        XCTAssertTrue(sessionCard.waitForExistence(timeout: 5), "Fixture session card missing")

        // 3. Open the (harmless, plain-shell) terminal session.
        sessionCard.click()
        let terminal = app.descendants(matching: .any)["session.splitGroup"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10), "Terminal did not appear")

        // 4. Back to the dashboard.
        let backButton = app.descendants(matching: .any)["session.backButton"]
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        backButton.click()
        XCTAssertTrue(dashboard.waitForExistence(timeout: 5), "Back navigation failed")

        let sessionRow = app.descendants(matching: .any)["dashboard.session.claude: demo task"]
        XCTAssertTrue(sessionRow.waitForExistence(timeout: 5))
        sessionRow.click()
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
    }

    /// The project's tabs sit in the window's title-bar row, where AppKit's
    /// title bar takes clicks first. A real click has to reach them.
    func testProjectTitleBarTabsTakeClicks() {
        let dashboard = app.descendants(matching: .any)["dashboard.container"]
        XCTAssertTrue(dashboard.waitForExistence(timeout: 10))
        let runTab = app.descendants(matching: .any)["dashboard.area.run"]
        XCTAssertTrue(runTab.waitForExistence(timeout: 5))
        runTab.click()
        XCTAssertTrue(
            app.descendants(matching: .any)["run.container"].waitForExistence(timeout: 5),
            "Clicking the Run tab in the title bar did not switch the page"
        )
    }

    /// A pinned page replaces the window's content — no new window — and the
    /// home button in the title bar brings the projects back.
    func testPinnedPageOpensInPlaceAndHomeReturns() {
        let dashboard = app.descendants(matching: .any)["dashboard.container"]
        XCTAssertTrue(dashboard.waitForExistence(timeout: 10))
        let windowsBefore = app.windows.count
        let home = app.descendants(matching: .any)["shell.homeButton"]
        XCTAssertFalse(home.exists, "Home is shown while already home")
        // The sidebar's search field is off by default, so the title bar keeps its own.
        XCTAssertTrue(app.descendants(matching: .any)["sidebar.paletteButton"].exists)

        let tile = app.descendants(matching: .any)["sidebar.pinned.extensions"]
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        // Rest on it until its help shows, then click through the help.
        tile.hover()
        sleep(2)
        let help = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        help.name = "Hover-help"
        help.lifetime = .keepAlways
        add(help)
        tile.click()
        XCTAssertTrue(
            app.descendants(matching: .any)["extensions.titleBar"].waitForExistence(timeout: 5),
            "The Extensions page did not open in the window"
        )
        XCTAssertEqual(app.windows.count, windowsBefore, "A pinned page opened a window of its own")
        XCTAssertTrue(app.descendants(matching: .any)["extensions.search"].waitForExistence(timeout: 5),
                      "The sidebar did not switch to the page's sections")

        XCTAssertTrue(home.waitForExistence(timeout: 5))
        let capture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        capture.name = "Away-from-home"
        capture.lifetime = .keepAlways
        add(capture)
        home.click()
        XCTAssertTrue(dashboard.waitForExistence(timeout: 5), "Home did not bring the project back")
        XCTAssertTrue(app.descendants(matching: .any)["sidebar.container"].waitForExistence(timeout: 5))
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: home)
        waitForExpectations(timeout: 5)
        let homeCapture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        homeCapture.name = "Home"
        homeCapture.lifetime = .keepAlways
        add(homeCapture)
    }

    /// With the sidebar's own search field on, the title bar's search button
    /// steps aside while the sidebar is showing, and comes back when it hides.
    func testTitleBarSearchOnlyWhenSidebarSearchIsHidden() {
        app.terminate()
        // Valued arguments go before the boolean flags, or the window never opens.
        app.launchArguments = [
            "-ui-testing", "-reset-state", "-fixture", "demo", "-route", "project",
            "-settings-pane", "sidebarPages",
            "-window-width", "1100", "-window-height", "720", "-disable-animations",
        ]
        app.launch()
        let toggle = app.descendants(matching: .any)["sidebarSettings.showsSearch"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.click()

        let main = app.windows.matching(NSPredicate(format: "identifier != 'settings' AND title != 'Sidebar'")).firstMatch
        main.click()
        let field = app.descendants(matching: .any)["sidebar.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let titleSearch = app.descendants(matching: .any)["sidebar.paletteButton"]
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: titleSearch)
        waitForExpectations(timeout: 5)

        app.descendants(matching: .any)["sidebar.toggleButton"].firstMatch.click()
        let titleSearchBack = titleSearch.waitForExistence(timeout: 5)
        let hiddenShot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        hiddenShot.name = "Sidebar-hidden"
        hiddenShot.lifetime = .keepAlways
        add(hiddenShot)
        XCTAssertTrue(titleSearchBack, "With the sidebar hidden, the title bar lost its search")
        // The sidebar's visibility outlives the run (it is a user default),
        // so it goes back the way it was found.
        // Clicked straight away, with its hover help likely open: the help
        // must not take the click.
        app.descendants(matching: .any)["sidebar.toggleButton"].firstMatch.click()
        let back = field.waitForExistence(timeout: 5)
        XCTAssertTrue(back, "Showing the sidebar again did not bring its search back")
    }

    /// A new window starts with none of the projects, offers the ones the
    /// other window holds, and opens one into itself.
    func testNewWindowOffersExistingProjects() {
        let dashboard = app.descendants(matching: .any)["dashboard.container"]
        XCTAssertTrue(dashboard.waitForExistence(timeout: 10))
        let before = app.windows.count
        app.typeKey("n", modifierFlags: .command)
        let grew = NSPredicate(format: "count > \(before)")
        expectation(for: grew, evaluatedWith: app.windows)
        waitForExpectations(timeout: 5)
        let empty = app.descendants(matching: .any)["newWindow.New Empty Window"]
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        empty.click()
        let offer = app.buttons["sidebar.openExisting.demo-project"]
        let found = offer.waitForExistence(timeout: 5)
        let capture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        capture.name = "New-window"
        capture.lifetime = .keepAlways
        add(capture)
        XCTAssertTrue(found)
        // The row reports no frame of its own inside its scroll view, so the
        // click lands just under the list's heading, where the first row is.
        let heading = app.windows.firstMatch.staticTexts["OPEN ONE YOU ALREADY HAVE"]
        XCTAssertTrue(heading.exists)
        heading.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: 34)).click()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: offer)
        waitForExpectations(timeout: 5)
    }

    /// The title bar's run button changes shape with the run: it starts the
    /// default configuration, shows it running, and stops it again.
    func testTitleBarRunButtonFollowsTheRun() {
        let dashboard = app.descendants(matching: .any)["dashboard.container"]
        XCTAssertTrue(dashboard.waitForExistence(timeout: 10))
        let run = app.descendants(matching: .any)["session.runButton"]
        XCTAssertTrue(run.waitForExistence(timeout: 5))
        XCTAssertEqual(run.value as? String, "ready")
        run.click()
        let active = NSPredicate(format: "value == 'running' OR value == 'starting'")
        expectation(for: active, evaluatedWith: run)
        waitForExpectations(timeout: 10)
        run.click()
        let stopped = NSPredicate(format: "value == 'ready' OR value BEGINSWITH 'failed'")
        expectation(for: stopped, evaluatedWith: run)
        waitForExpectations(timeout: 15)
    }

    func testUpdateChannelPersistsAcrossRelaunch() {
        func openAbout() {
            let settingsButton = app.descendants(matching: .any)["sidebar.settingsButton"]
            XCTAssertTrue(settingsButton.waitForExistence(timeout: 10))
            settingsButton.click()
            let about = app.descendants(matching: .any)["settings.pane.about"]
            XCTAssertTrue(about.waitForExistence(timeout: 5))
            about.click()
        }
        openAbout()
        let picker = app.popUpButtons["settings.about.updateChannel"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertEqual(picker.value as? String, "Stable")
        picker.click()
        app.menuItems["Edge"].click()
        XCTAssertEqual(picker.value as? String, "Edge")
        app.terminate()
        app.launchArguments.removeAll { $0 == "-reset-state" }
        app.launchArguments.insert(contentsOf: ["-route", "project"], at: 0)
        app.launch()
        app.activate()
        if !app.descendants(matching: .any)["sidebar.settingsButton"].waitForExistence(timeout: 5) {
            app.typeKey("n", modifierFlags: .command)
        }
        openAbout()
        XCTAssertEqual(picker.value as? String, "Edge")
        picker.click()
        app.menuItems["Stable"].click()
        XCTAssertEqual(picker.value as? String, "Stable")
    }

    func testSettingsWindowOpens() {
        let settingsButton = app.descendants(matching: .any)["sidebar.settingsButton"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10))
        settingsButton.click()
        let settings = app.descendants(matching: .any)["settings.container"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Settings window did not open")
    }

    /// The palette opens Extensions in the window it was opened from, and the
    /// sections in the sidebar switch the page.
    func testExtensionsWindowOpensFromCommandPaletteAndNavigates() {
        app.typeKey("k", modifierFlags: .command)
        let search = app.textFields["palette.searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.click()
        search.typeText("extens")

        let result = app.staticTexts["Extensions"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        search.typeKey(.return, modifierFlags: [])

        let extensions = app.descendants(matching: .any)["extensions.container"]
        guard extensions.waitForExistence(timeout: 10) else {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.lifetime = .keepAlways
            add(attachment)
            XCTFail(app.debugDescription)
            return
        }

        let skills = app.descendants(matching: .any)["extensions.section.skills"]
        XCTAssertTrue(skills.waitForExistence(timeout: 5))
        skills.click()
        XCTAssertTrue(
            app.descendants(matching: .any)["extensions.content.skills"]
                .waitForExistence(timeout: 5)
        )
    }

    func testAttentionCenterListsAndResolvesRows() {
        app.terminate()
        app.launchArguments.append("-attention-fixture")
        app.launch()
        app.activate()

        let bell = app.descendants(matching: .any)["sidebar.attentionButton"]
        XCTAssertTrue(bell.waitForExistence(timeout: 10))
        bell.click()

        let panel = app.descendants(matching: .any)["attention.panel"]
        XCTAssertTrue(panel.waitForExistence(timeout: 10))

        let failure = app.descendants(matching: .any)["attention.item.test:fixture"]
        XCTAssertTrue(failure.waitForExistence(timeout: 5))

        app.descendants(matching: .any)["attention.resolve.test:fixture"].click()
        XCTAssertTrue(failure.waitForNonExistence(timeout: 5))
    }

    func testClosedSessionHistoryCanBeResumed() {
        let history = app.descendants(matching: .any)["dashboard.sessionHistory"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))

        let closedSession = app.descendants(matching: .any)[
            "dashboard.session.codex: past task"
        ]
        for _ in 0..<4 where !closedSession.exists {
            app.descendants(matching: .any)["dashboard.container"].swipeUp()
        }
        XCTAssertTrue(closedSession.waitForExistence(timeout: 5))
        closedSession.click()

        let terminal = app.descendants(matching: .any)["session.splitGroup"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
    }

    func testAgentAndTranscriptSettingsAreAvailable() {
        let settingsButton = app.descendants(matching: .any)["sidebar.settingsButton"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10))
        settingsButton.click()

        let agentsPane = app.descendants(matching: .any)["settings.pane.agents"]
        XCTAssertTrue(agentsPane.waitForExistence(timeout: 10))
        agentsPane.click()
        XCTAssertTrue(app.descendants(matching: .any)["settings.agents.rescan"].waitForExistence(timeout: 5))

        let dataPane = app.descendants(matching: .any)["settings.pane.privacyData"]
        XCTAssertTrue(dataPane.waitForExistence(timeout: 5))
        dataPane.click()

        let retention = app.descendants(matching: .any)["settings.transcripts.retention"]
        XCTAssertTrue(retention.waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.descendants(matching: .any)["settings.transcripts.clear"].exists
        )
    }

    func testQuitBehaviorOptionsAreAvailable() {
        let settingsButton = app.descendants(matching: .any)["sidebar.settingsButton"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10))
        settingsButton.click()

        // Quit behaviour moved to Genel, as an inline picker rather than two
        // hand-rolled radio rows.
        let general = app.descendants(matching: .any)["settings.pane.general"]
        XCTAssertTrue(general.waitForExistence(timeout: 10))
        general.click()

        let quitPicker = app.descendants(matching: .any)["settings.agentBehavior.quit"]
        XCTAssertTrue(quitPicker.waitForExistence(timeout: 5))
        XCTAssertTrue(app.radioButtons["Keep sessions running"].exists)
        XCTAssertTrue(app.radioButtons["Terminate all agents on quit"].exists)
    }

    /// Switching multi-select on has to put a checkbox on every session row.
    /// The rows are hosted inside an outline view, so they are built once and
    /// keep what they were given: without an explicit rebuild the mode turned on
    /// and nothing about the rows changed.
    func testMultiSelectModePutsCheckboxesOnSessionRows() {
        let toggle = app.descendants(matching: .any)["sidebar.multiSelectButton"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))

        let checkbox = app.descendants(matching: .any)["sidebar.select.terminal"]
        XCTAssertFalse(checkbox.exists, "The checkbox is there before the mode is on")

        toggle.click()
        XCTAssertTrue(
            checkbox.waitForExistence(timeout: 5),
            "Turning multi-select on left the session rows without their checkboxes"
        )

        toggle.click()
        XCTAssertTrue(
            checkbox.waitForNonExistence(timeout: 5),
            "Turning multi-select off left the checkboxes behind"
        )
    }

    /// Selecting a session moves the sidebar's highlight to it. The row that had
    /// it has to give it up — it kept it while the rows were never rebuilt.
    func testSelectingASessionMovesTheSidebarHighlight() {
        let terminal = app.descendants(matching: .any)["sidebar.session.terminal"]
        let claude = app.descendants(matching: .any)["sidebar.session.claude: demo task"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        XCTAssertTrue(claude.waitForExistence(timeout: 5))

        terminal.click()
        XCTAssertTrue(
            app.descendants(matching: .any)["session.splitGroup"].waitForExistence(timeout: 10),
            "Clicking a sidebar session did not open it"
        )
        XCTAssertTrue(terminal.isSelected, "The clicked row is not marked as selected")

        claude.click()
        XCTAssertTrue(
            app.descendants(matching: .any)["session.splitGroup"].waitForExistence(timeout: 10)
        )
        XCTAssertTrue(claude.isSelected)
        XCTAssertFalse(
            terminal.isSelected,
            "The row that lost the selection kept its highlight"
        )
    }

    func testNewWindowCommandRestoresClosedMainWindow() {
        let mainWindow = app.windows["Uncoil"]
        XCTAssertTrue(mainWindow.waitForExistence(timeout: 10))
        mainWindow.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(mainWindow.waitForNonExistence(timeout: 5))

        app.typeKey("n", modifierFlags: .command)

        XCTAssertTrue(
            app.windows["Uncoil"].waitForExistence(timeout: 10),
            "The new-window command did not recreate the main window"
        )
    }

    func testSessionPopoutFromContextMenu() {
        let sessionRow = app.descendants(matching: .any)["sidebar.session.terminal"]
        XCTAssertTrue(sessionRow.waitForExistence(timeout: 10))
        sessionRow.rightClick()
        let popoutAction = app.menuItems["Open in a New Window"]
        XCTAssertTrue(popoutAction.waitForExistence(timeout: 5))
        popoutAction.click()

        let popout = app.windows["Session"]
        XCTAssertTrue(popout.waitForExistence(timeout: 10), "Session popout window did not appear")
        // The popped-out session carries the same title bar as in the main
        // window, and its leading button really takes a click.
        let bar = popout.descendants(matching: .any)["session.titleBar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "The popout has no title bar")
        let capture = XCTAttachment(screenshot: popout.screenshot())
        capture.name = "Session-popout-title-bar"
        capture.lifetime = .keepAlways
        add(capture)
        popout.descendants(matching: .any)["session.backButton"].click()
        let closed = NSPredicate(format: "exists == false")
        expectation(for: closed, evaluatedWith: popout)
        waitForExpectations(timeout: 5)
    }

    func testDragSessionCreatesSplitPane() {
        let primary = app.descendants(matching: .any)["dashboard.session.terminal"]
        XCTAssertTrue(primary.waitForExistence(timeout: 10))
        primary.click()

        let container = app.descendants(matching: .any)["session.splitGroup"]
        XCTAssertTrue(container.waitForExistence(timeout: 10))

        let secondary = app.descendants(matching: .any)["sidebar.session.claude: demo task"]
        XCTAssertTrue(secondary.waitForExistence(timeout: 5))
        app.activate()
        secondary.click(forDuration: 0.5, thenDragTo: container)

        let splitPane = app.descendants(matching: .any)["session.splitPane"]
        XCTAssertTrue(splitPane.waitForExistence(timeout: 10), "Split session pane did not appear")
    }

    func testCodexStructuredApprovalPanelCanBeResolved() {
        app.terminate()
        app.launchArguments.append("-codex-approval-fixture")
        app.launch()
        app.activate()

        let project = app.descendants(matching: .any)["sidebar.project.demo-project"]
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.hover()
        let launcher = app.descendants(matching: .any)["launcher.codex"]
        XCTAssertTrue(launcher.waitForExistence(timeout: 10))
        launcher.click()

        let panel = app.descendants(matching: .any)["session.codexApproval"]
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        XCTAssertTrue(
            app.descendants(matching: .any)["session.codexApproval.accept"].exists
        )
        XCTAssertTrue(
            app.descendants(matching: .any)["session.codexApproval.session"].exists
        )
        let decline = app.descendants(matching: .any)["session.codexApproval.decline"]
        XCTAssertTrue(decline.exists)
        decline.click()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    }
}
