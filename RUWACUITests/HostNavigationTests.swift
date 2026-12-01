import XCTest

final class HostNavigationTests: XCTestCase {
    @MainActor
    func testTerminalColorToggleAndFullscreenKeepTheSelectedSnapshot() {
        let app = XCUIApplication()
        app.launch()
        open("Workbench", in: app)
        open("Workshop", in: app)
        open("Pane 1", in: app)

        let output = app.staticTexts["snapshot-output"]
        XCTAssertTrue(output.waitForExistence(timeout: 8))
        let original = output.label
        XCTAssertTrue(original.contains("24 checks passed"))

        app.buttons["Terminal options"].tap()
        XCTAssertTrue(app.buttons["Read recent output"].waitForExistence(timeout: 8))
        app.buttons["Turn terminal colors off"].tap()
        XCTAssertEqual(output.label, original)

        app.buttons["Fullscreen terminal"].tap()
        let exit = app.buttons["Exit fullscreen"]
        XCTAssertTrue(exit.waitForExistence(timeout: 8))
        let fullscreenOutput = app.staticTexts["fullscreen-snapshot-output"]
        XCTAssertEqual(fullscreenOutput.label, original)

        app.buttons["fullscreen-refresh"].tap()
        XCTAssertTrue(exit.waitForExistence(timeout: 8))
        app.buttons["fullscreen-terminal-options"].tap()
        XCTAssertTrue(app.buttons["Read recent output"].waitForExistence(timeout: 8))
        app.buttons["Turn terminal colors on"].tap()
        XCTAssertEqual(fullscreenOutput.label, original)
        exit.tap()
        XCTAssertTrue(app.staticTexts["Demo snapshot · Read-only"].waitForExistence(timeout: 8))
        XCTAssertEqual(output.label, original)
    }

    @MainActor
    func testHostOpensAReadOnlySnapshotAndEndedHistory() {
        let app = XCUIApplication()
        app.launch()

        open("Workbench", in: app)
        open("Workshop", in: app)
        open("Pane 1", in: app)
        let output = app.staticTexts["snapshot-output"]
        XCTAssertTrue(output.waitForExistence(timeout: 8))
        XCTAssertTrue(output.label.contains("24 checks passed"))
        XCTAssertTrue(app.staticTexts["Demo snapshot · Read-only"].exists)

        app.terminate()
        app.launch()
        open("Workbench", in: app)
        open("Archived session", in: app)
        open("Terminal", in: app)
        XCTAssertTrue(output.waitForExistence(timeout: 8))
        XCTAssertTrue(output.label.contains("Process exited with status 0"))
        XCTAssertTrue(app.staticTexts["Saved output · Read-only"].exists)
    }

    @MainActor
    func testUnavailableHostCanRetryAndEmptyHostHasNoSessions() {
        let app = XCUIApplication()
        app.launch()

        open("Unavailable host", in: app)
        let error = app.staticTexts["Connection Failed"]
        XCTAssertTrue(error.waitForExistence(timeout: 8))
        app.buttons["Retry"].tap()
        XCTAssertTrue(error.waitForExistence(timeout: 8))

        app.terminate()
        app.launch()
        open("Empty host", in: app)
        XCTAssertTrue(app.staticTexts["No Sessions"].waitForExistence(timeout: 8))
    }

    @MainActor
    private func open(_ title: String, in app: XCUIApplication) {
        let row = app.staticTexts[title]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
    }
}
