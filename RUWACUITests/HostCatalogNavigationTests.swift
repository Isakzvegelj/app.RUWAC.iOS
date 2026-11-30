import XCTest

final class HostCatalogNavigationTests: XCTestCase {
    @MainActor
    func testAddHostValidatesAndPersistsAcrossLaunches() {
        let app = isolatedApp()
        app.launch()
        app.buttons["Add Host"].tap()
        let save = app.buttons["Save Host"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        save.tap()
        XCTAssertTrue(app.alerts.staticTexts["Enter a host name."].waitForExistence(timeout: 8))
        app.alerts.buttons["OK"].tap()

        let name = app.textFields["host-name"]
        name.tap()
        name.typeText("Manual fixture")
        let address = app.textFields["host-address"]
        address.tap()
        address.typeText("manual.example")
        save.tap()
        XCTAssertTrue(app.staticTexts["Manual fixture"].waitForExistence(timeout: 8))

        app.terminate()
        app.launch()
        let saved = app.staticTexts["Manual fixture"]
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["manual.example:9223"].exists)
        saved.tap()
        XCTAssertTrue(app.navigationBars["Manual fixture"].waitForExistence(timeout: 8), app.debugDescription)
        let authentication = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ OR value == %@", "Phone SSH key", "Phone SSH key")).firstMatch
        XCTAssertTrue(authentication.waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    func testImportOpensNativeFilesPickerAndCanCancel() {
        let app = isolatedApp()
        app.launch()
        app.buttons["Import JSON"].tap()
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 8))
        cancel.tap()
        XCTAssertTrue(app.staticTexts["No saved hosts"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["host-import-summary"].exists)
    }

    @MainActor
    func testImportCancelAndExplicitCorrectionApproval() {
        let app = isolatedApp()
        app.launchEnvironment["RUWAC_UI_TEST_HOST_JSON"] = """
            {"schema":"ruwac.hosts.v1","hosts":[
              {"id":"node","name":"Imported fixture","hostname":"original.example","port":22,"username":"user"}
            ]}
            """
        app.launch()
        app.buttons["Import JSON"].tap()
        let summary = app.staticTexts["host-import-summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertEqual(summary.label, "1 new · 0 corrections · 0 already saved")
        XCTAssertTrue(app.staticTexts["Imported fixture"].exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["No saved hosts"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Imported fixture"].exists)

        app.buttons["Import JSON"].tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        app.buttons["Import Hosts"].tap()
        XCTAssertTrue(app.staticTexts["user@original.example:22"].waitForExistence(timeout: 8))

        app.terminate()
        app.launchEnvironment["RUWAC_UI_TEST_HOST_JSON"] = """
            {"schema":"ruwac.hosts.v1","hosts":[
              {"id":"node","name":"Imported fixture","hostname":"corrected.example","port":22,"username":"user"},
              {"id":"extra","name":"Extra fixture","hostname":"extra.example"}
            ]}
            """
        app.launch()
        app.buttons["Import JSON"].tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertEqual(summary.label, "1 new · 1 corrections · 0 already saved")
        let apply = app.buttons["Import Hosts"]
        XCTAssertFalse(apply.isEnabled)
        let approval = app.switches["approve-host-corrections"]
        if approval.switches.firstMatch.exists {
            approval.switches.firstMatch.tap()
        } else {
            approval.tap()
        }
        XCTAssertTrue(apply.isEnabled)
        apply.tap()
        XCTAssertTrue(app.staticTexts["user@corrected.example:22"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Extra fixture"].exists)
        XCTAssertFalse(app.staticTexts["user@original.example:22"].exists)
    }

    @MainActor
    private func isolatedApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["RUWAC_UI_TEST_CATALOG"] = UUID().uuidString
        return app
    }
}
