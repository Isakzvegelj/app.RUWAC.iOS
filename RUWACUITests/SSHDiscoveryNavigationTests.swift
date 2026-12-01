import XCTest

private func scopedCatalog(_ hosts: [[String: Any]]) throws -> Data {
    let run = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    let scoped = hosts.map { host in
        var value = host
        if let username = host["username"] as? String { value["username"] = username + "@" + run }
        return value
    }
    return try JSONSerialization.data(withJSONObject: ["schema": "ruwac.hosts.v1", "hosts": scoped])
}

final class SSHDiscoveryNavigationTests: XCTestCase {
    @MainActor
    func testFirstUseVerifiesThenShowsReadOnlyPaneOutput() throws {
        let fixture = try Fixture.read()
        let app = try openSavedHost(fixture: fixture, fingerprint: "", username: "fixture")
        let discover = app.buttons["Discover Sessions"]
        XCTAssertTrue(discover.waitForExistence(timeout: 8))
        discover.tap()
        let fingerprint = app.staticTexts["ssh-fingerprint"]
        XCTAssertTrue(fingerprint.waitForExistence(timeout: 12))
        XCTAssertEqual(fingerprint.label, fixture.fingerprint)
        let approve = app.buttons["Save Fingerprint"]
        XCTAssertFalse(approve.isEnabled)
        let toggle = app.switches["ssh-fingerprint-confirmation"]
        let control = toggle.switches.firstMatch
        if control.exists { control.tap() } else { toggle.tap() }
        XCTAssertTrue(approve.isEnabled)
        approve.tap()

        XCTAssertTrue(discover.waitForExistence(timeout: 8))
        discover.tap()
        try signIn(app, password: fixture.password)
        let session = app.staticTexts["SSH fixture session"]
        XCTAssertTrue(session.waitForExistence(timeout: 12))
        session.tap()
        try signIn(app, password: fixture.password)
        XCTAssertTrue(app.staticTexts["SSH build window"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["SSH shell window"].exists)
        let ended = app.descendants(matching: .any)
            .matching(identifier: "pane_" + String(repeating: "1", count: 32)).firstMatch
        XCTAssertTrue(ended.exists)
        XCTAssertTrue(ended.label.contains("Ended") || (ended.value as? String) == "Ended")
        XCTAssertTrue(app.buttons["Refresh Inventory"].exists)
        let running = app.descendants(matching: .any)
            .matching(identifier: "pane_" + String(repeating: "2", count: 32)).firstMatch
        XCTAssertTrue(running.exists)
        running.tap()
        try signIn(app, password: fixture.password)
        let output = app.staticTexts["snapshot-output"]
        XCTAssertTrue(output.waitForExistence(timeout: 12))
        XCTAssertEqual(output.label, "SSH running pane output")
        XCTAssertTrue(app.staticTexts["Live snapshot · Read-only"].exists)
        app.buttons["Terminal options"].tap()
        app.buttons["Turn terminal colors off"].tap()
        app.buttons["Refresh"].tap()
        XCTAssertTrue(output.waitForExistence(timeout: 12))
        XCTAssertEqual(output.label, "SSH running pane output")
        app.buttons["Terminal options"].tap()
        XCTAssertTrue(app.buttons["Turn terminal colors on"].exists)
    }

    @MainActor
    func testConfirmedInputLiveOutputAndReconnectPreserveTheDraft() throws {
        let fixture = try Fixture.read()
        let app = try openSavedHost(fixture: fixture, fingerprint: fixture.fingerprint, username: "reconnect")
        app.buttons["Discover Sessions"].tap()
        try signIn(app, password: fixture.password)
        let session = app.staticTexts["SSH fixture session"]
        XCTAssertTrue(session.waitForExistence(timeout: 12))
        session.tap()
        try signIn(app, password: fixture.password)
        let pane = app.descendants(matching: .any)
            .matching(identifier: "pane_" + String(repeating: "2", count: 32)).firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 12))
        pane.tap()
        try signIn(app, password: fixture.password)
        let input = app.descendants(matching: .any).matching(identifier: "terminal-draft").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 12))
        input.tap()
        input.typeText("hello")
        let output = app.staticTexts["snapshot-output"]
        XCTAssertTrue(waitForLabel(output, containing: "Live tick 3"))
        XCTAssertTrue(app.staticTexts["Disconnected · Last output"].waitForExistence(timeout: 15))
        XCTAssertEqual(input.value as? String, "hello")
        XCTAssertFalse(app.buttons["Send to terminal"].isEnabled)
        app.buttons["Reconnect"].tap()
        try signIn(app, password: fixture.password)
        XCTAssertTrue(waitForLabel(output, containing: "Enter receipts 0"))
        XCTAssertEqual(input.value as? String, "hello")
        let send = app.buttons["Send to terminal"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: send)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed)
        send.tap()
        let confirmation = app.buttons["Paste and Send Enter"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        XCTAssertTrue(output.label.contains("Enter receipts 0"))
        confirmation.tap()
        XCTAssertTrue(waitForLabel(output, containing: "Enter receipts 1"))
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String) -> Bool {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        return XCTWaiter.wait(for: [expected], timeout: 12) == .completed
    }

    @MainActor
    func testSavedThreadSearchAndResumeKeepTheOriginalTerminalDraft() throws {
        let fixture = try Fixture.read()
        let app = try openSavedHost(fixture: fixture, fingerprint: fixture.fingerprint, username: "threads-ui")
        app.buttons["Discover Sessions"].tap()
        try signIn(app, password: fixture.password)
        let session = app.staticTexts["SSH fixture session"]
        XCTAssertTrue(session.waitForExistence(timeout: 12))
        session.tap()
        try signIn(app, password: fixture.password)
        let pane = app.descendants(matching: .any)
            .matching(identifier: "pane_" + String(repeating: "2", count: 32)).firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 12))
        pane.tap()
        try signIn(app, password: fixture.password)
        let draft = app.descendants(matching: .any).matching(identifier: "terminal-draft").firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 12))
        draft.tap()
        draft.typeText("keep this")

        app.buttons["Threads"].tap()
        let codex = app.descendants(matching: .any)
            .matching(identifier: "saved-thread-aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa").firstMatch
        XCTAssertTrue(app.navigationBars["Saved Threads"].waitForExistence(timeout: 8))
        let query = app.textFields["Find thread or folder"]
        query.tap()
        query.typeText("Codex fixture")
        app.buttons["thread-search-submit"].tap()
        XCTAssertTrue(codex.waitForExistence(timeout: 12), app.debugDescription)
        codex.tap()
        let confirm = app.alerts.buttons["Resume Thread"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.tap()
        let output = app.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "snapshot-output", "Resumed fixture output"
        )).firstMatch
        XCTAssertTrue(app.navigationBars["Codex fixture thread"].waitForExistence(timeout: 12))
        XCTAssertTrue(output.waitForExistence(timeout: 12))
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 12))
        XCTAssertEqual(draft.value as? String, "keep this")

        app.buttons["Threads"].tap()
        app.buttons["Claude"].tap()
        let claude = app.descendants(matching: .any)
            .matching(identifier: "saved-thread-bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb").firstMatch
        XCTAssertTrue(claude.waitForExistence(timeout: 12), app.debugDescription)
        claude.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.tap()
        XCTAssertTrue(app.navigationBars["Claude fixture thread"].waitForExistence(timeout: 12))
        XCTAssertTrue(output.waitForExistence(timeout: 12))
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 12))
        XCTAssertEqual(draft.value as? String, "keep this")
    }

    @MainActor
    func testRemovingActiveBookmarkReturnsToTheOtherOpenConnection() throws {
        let fixture = try Fixture.read()
        let app = try openSavedHost(fixture: fixture, fingerprint: fixture.fingerprint,
                                    username: "interactive", secondHost: true)
        app.buttons["Connection Tabs"].tap()
        app.buttons["open-host-second-fixture"].tap()
        let remove = app.buttons["remove-saved-host"]
        XCTAssertTrue(remove.waitForExistence(timeout: 8))
        remove.tap()
        let alert = app.alerts["Remove Saved Host?"]
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["host-tab-second-fixture"].isSelected)
        remove.tap()
        alert.buttons["Remove Host"].tap()
        XCTAssertTrue(app.buttons["Discover Sessions"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Connection Tabs"].exists)
        app.buttons["Discover Sessions"].tap()
        XCTAssertTrue(app.secureTextFields["ssh-password"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "interactive@", "127.0.0.1")).firstMatch.exists)
    }

    @MainActor
    func testSwitchHostsKeepsPaneNavigationAndUnsentDraft() throws {
        let fixture = try Fixture.read()
        let app = try openSavedHost(fixture: fixture, fingerprint: fixture.fingerprint,
                                    username: "interactive", secondHost: true)
        app.buttons["Discover Sessions"].tap()
        try signIn(app, password: fixture.password)
        let session = app.staticTexts["SSH fixture session"]
        XCTAssertTrue(session.waitForExistence(timeout: 12))
        session.tap()
        try signIn(app, password: fixture.password)
        let pane = app.buttons["pane_" + String(repeating: "2", count: 32)]
        XCTAssertTrue(pane.waitForExistence(timeout: 12))
        pane.tap()
        try signIn(app, password: fixture.password)
        let draft = app.descendants(matching: .any).matching(identifier: "terminal-draft").firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 12))
        draft.tap()
        draft.typeText("unsent tab draft")
        app.buttons["Connection Tabs"].tap()
        let second = app.buttons["open-host-second-fixture"]
        XCTAssertTrue(second.waitForExistence(timeout: 8))
        second.tap()
        XCTAssertTrue(app.buttons["host-tab-second-fixture"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["host-tab-second-fixture"].isSelected)
        XCTAssertFalse(draft.exists)
        app.buttons["host-tab-ssh-fixture"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 12))
        XCTAssertEqual(draft.value as? String, "unsent tab draft")
        app.buttons["Connection Tabs"].tap()
        app.buttons["Close Current Tab"].tap()
        XCTAssertTrue(app.buttons["host-tab-second-fixture"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["host-tab-second-fixture"].isSelected)
        XCTAssertFalse(app.buttons["host-tab-ssh-fixture"].exists)
    }

    @MainActor
    func testChangedHostKeyBlocksBeforeAuthentication() throws {
        let fixture = try Fixture.read()
        let app = try openSavedHost(
            fixture: fixture, fingerprint: "SHA256:" + String(repeating: "A", count: 43), username: "wrong-pin"
        )
        app.buttons["Discover Sessions"].tap()
        try signIn(app, password: fixture.password)
        let refusal = app.staticTexts["ssh-discovery-error"]
        XCTAssertTrue(refusal.waitForExistence(timeout: 12))
        XCTAssertTrue(refusal.label.contains("no longer matches"))
        XCTAssertFalse(app.staticTexts["SSH fixture session"].exists)
    }

    @MainActor
    private func openSavedHost(fixture: Fixture, fingerprint: String, username: String, secondHost: Bool = false) throws -> XCUIApplication {
        let host: [String: Any] = [
            "id": "ssh-fixture", "name": "SSH fixture host", "hostname": "127.0.0.1", "port": fixture.port,
            "username": username, "auth": "PASSWORD", "fingerprint": fingerprint, "executable": "/fixture/ruwac",
            "socket": "/fixture/socket path",
        ]
        var hosts = [host]
        if secondHost {
            var other = host
            other["id"] = "second-fixture"
            other["username"] = "fixture"
            hosts.append(other)
        }
        let data = try scopedCatalog(hosts)
        let app = XCUIApplication()
        app.launchEnvironment["RUWAC_UI_TEST_CATALOG"] = UUID().uuidString
        app.launchEnvironment["RUWAC_UI_TEST_HOST_JSON"] = String(decoding: data, as: UTF8.self)
        app.launch()
        app.buttons["Import JSON"].tap()
        let commit = app.buttons["Import Hosts"]
        XCTAssertTrue(commit.waitForExistence(timeout: 8))
        commit.tap()
        let saved = app.descendants(matching: .any).matching(identifier: "saved-host-ssh-fixture").firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        saved.tap()
        return app
    }

    @MainActor
    private func signIn(_ app: XCUIApplication, password: String) throws {
        let field = app.secureTextFields["ssh-password"]
        guard field.waitForExistence(timeout: 8) else {
            XCTFail("SSH password prompt did not appear")
            throw NSError(domain: "Fixture", code: 1)
        }
        field.tap()
        field.typeText(password)
        app.buttons["Sign In"].tap()
    }

    private struct Fixture: Decodable {
        let port: Int
        let fingerprint: String
        let password: String

        static func read() throws -> Self {
            guard let raw = ProcessInfo.processInfo.environment["RUWAC_SSH_FIXTURE"] else {
                throw XCTSkip("Start the isolated SSH fixture to run the saved host acceptance tests.")
            }
            return try JSONDecoder().decode(Self.self, from: Data(raw.utf8))
        }
    }
}
