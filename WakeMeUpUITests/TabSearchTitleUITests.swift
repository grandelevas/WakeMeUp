import XCTest

/// The large title used to sit under the pinned search field until the list was pulled down.
/// On every tab the title stays above the field, at rest and after a scroll, and a result still opens.
final class TabSearchTitleUITests: XCTestCase {
    private struct Tab {
        var buttonID: String
        var titleID: String
        var fieldID: String
        var shotName: String
    }

    private let tabs = [
        Tab(buttonID: "tab-button-alarms", titleID: "tab-title-alarms", fieldID: "app-search-alarms", shotName: "alarms"),
        Tab(buttonID: "tab-button-nap", titleID: "tab-title-nap", fieldID: "app-search-nap", shotName: "nap"),
        Tab(buttonID: "tab-button-sharing", titleID: "tab-title-sharing", fieldID: "app-search-sharing", shotName: "sharing"),
        Tab(buttonID: "tab-button-calendar", titleID: "tab-title-calendar", fieldID: "app-search-calendar", shotName: "calendar"),
        Tab(buttonID: "tab-button-achievements", titleID: "tab-title-achievements", fieldID: "app-search-achievements", shotName: "achievements")
    ]

    func testTitlesStayAboveTheSearchField() {
        let app = XCUIApplication()
        app.launchArguments = ["-WakeMeUpDemo", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let alarmsTitle = app.staticTexts["tab-title-alarms"]
        XCTAssertTrue(alarmsTitle.waitForExistence(timeout: 20), "Alarms title did not appear. \(dump(app))")

        for tab in tabs {
            open(tab, in: app)
            assertTitleAboveSearch(tab, in: app)
            saveShot("\(tab.shotName)-rest", app)
            XCTAssertTrue(visibleControl("open-settings", in: app).isHittable)
            if tab.buttonID == "tab-button-alarms" {
                XCTAssertTrue(visibleControl("add-alarm", in: app).isHittable)
                XCTAssertTrue(visibleControl("alarms.edit", in: app).isHittable)
            }
            if tab.buttonID == "tab-button-calendar" {
                XCTAssertTrue(visibleControl("add-calendar-alarm", in: app).isHittable)
            }

            let field = searchField(tab.fieldID, in: app)
            XCTAssertTrue(field.isHittable)
            typeQuery("settings", into: field, in: app)

            let result = app.buttons["search-result-settings.home"]
            XCTAssertTrue(result.waitForExistence(timeout: 5), "No Settings result on \(tab.shotName). \(dump(app))")
            XCTAssertTrue(result.isHittable)
            assertTitleAboveSearch(tab, in: app)
            saveShot("\(tab.shotName)-query", app)

            let clear = visibleControl("app-search-clear", in: app)
            XCTAssertTrue(clear.waitForExistence(timeout: 2))
            clear.tap()
            dismissKeyboard(in: app)
        }

        open(tabs[0], in: app)
        let alarmsField = searchField("app-search-alarms", in: app)
        typeQuery("settings", into: alarmsField, in: app)
        let settingsResult = app.buttons["search-result-settings.home"]
        XCTAssertTrue(settingsResult.waitForExistence(timeout: 5))
        settingsResult.tap()
        let settings = app.descendants(matching: .any)["settings-screen"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "Search did not open Settings. \(dump(app))")

        let settingsBar = app.navigationBars["Settings"]
        XCTAssertTrue(settingsBar.waitForExistence(timeout: 5))
        let back = settingsBar.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 2))
        back.tap()
        let returned = app.staticTexts["tab-title-alarms"]
        let returnedDeadline = Date().addingTimeInterval(5)
        while !returned.isHittable && Date() < returnedDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        assertTitleAboveSearch(tabs[0], in: app)

        app.swipeUp()
        assertTitleAboveSearch(tabs[0], in: app)
        saveShot("alarms-scrolled", app)
        XCTAssertTrue(visibleControl("add-alarm", in: app).isHittable)
        XCTAssertTrue(visibleControl("open-settings", in: app).isHittable)
    }

    private func open(_ tab: Tab, in app: XCUIApplication) {
        let button = app.buttons[tab.buttonID]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "Missing \(tab.buttonID)")
        button.tap()
        let title = app.staticTexts[tab.titleID]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let deadline = Date().addingTimeInterval(5)
        while !title.isHittable && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
    }

    private func assertTitleAboveSearch(_ tab: Tab, in app: XCUIApplication) {
        let title = onScreen(app.staticTexts[tab.titleID], in: app)
        let field = searchField(tab.fieldID, in: app)
        XCTAssertTrue(title.exists, "Missing title \(tab.titleID)")
        XCTAssertTrue(field.exists, "Missing field \(tab.fieldID)")
        XCTAssertTrue(title.isHittable, "Title \(tab.titleID) is covered. frame \(title.frame) search \(field.frame)")
        XCTAssertTrue(field.isHittable, "Search field \(tab.fieldID) is not hittable. frame \(field.frame)")
        XCTAssertGreaterThan(title.frame.height, 15)
        XCTAssertLessThanOrEqual(
            title.frame.maxY,
            field.frame.minY + 1,
            "Title \(title.frame) overlaps the search field \(field.frame) on \(tab.shotName)"
        )
        XCTAssertFalse(title.frame.insetBy(dx: 0, dy: -1).intersects(field.frame))
    }

    private func searchField(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let text = app.textFields[identifier]
        if text.waitForExistence(timeout: 2) { return onScreen(text, in: app) }
        let search = app.searchFields[identifier]
        if search.waitForExistence(timeout: 2) { return onScreen(search, in: app) }
        return text
    }

    private func visibleControl(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let query = app.descendants(matching: .any).matching(identifier: identifier)
        let first = query.firstMatch
        guard first.waitForExistence(timeout: 3) else { return first }
        return onScreen(first, in: app)
    }

    /// A single tap often leaves the SwiftUI field without keyboard focus, and `typeText` then fails.
    /// Tap again until the field reports focus, then type the whole query once.
    private func typeQuery(_ text: String, into field: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let focused = NSPredicate(format: "hasKeyboardFocus == 1")
        var ready = false
        for attempt in 0..<4 {
            if attempt == 0 {
                field.tap()
            } else {
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            let expectation = XCTNSPredicateExpectation(predicate: focused, object: field)
            if XCTWaiter.wait(for: [expectation], timeout: 2) == .completed {
                ready = true
                break
            }
        }
        XCTAssertTrue(ready, "Search field did not take keyboard focus. \(dump(app))", file: file, line: line)
        guard ready else { return }
        field.typeText(text)
    }

    private func dismissKeyboard(in app: XCUIApplication) {
        guard app.keyboards.firstMatch.waitForExistence(timeout: 1) else { return }
        for label in ["Search", "search", "Return", "return", "Done"] {
            let key = app.keyboards.buttons[label]
            if key.exists {
                key.tap()
                return
            }
        }
        app.swipeDown()
    }

    private func onScreen(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        guard element.exists else { return element }
        let window = app.windows.firstMatch.frame
        let query = app.descendants(matching: .any).matching(identifier: element.identifier)
        let candidates = query.allElementsBoundByIndex.filter { candidate in
            candidate.exists
                && candidate.frame.width > 1
                && candidate.frame.height > 1
                && window.intersects(candidate.frame)
                && candidate.frame.minX >= -1
                && candidate.frame.minX < window.maxX
        }
        return candidates.first(where: \.isHittable) ?? candidates.first ?? element
    }

    private func saveShot(_ name: String, _ app: XCUIApplication) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)

        let env = ProcessInfo.processInfo.environment
        let raw = env["WAKE_SCREENSHOT_DIR"] ?? env["GITHUB_WORKSPACE"].map { $0 + "/screenshots/tab-titles" }
        guard let raw, !raw.isEmpty else { return }
        let directory = URL(fileURLWithPath: raw, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: directory.appendingPathComponent("\(name).png"))
    }

    private func dump(_ app: XCUIApplication) -> String {
        app.staticTexts.allElementsBoundByIndex.prefix(12).map(\.label).joined(separator: " | ")
    }
}
