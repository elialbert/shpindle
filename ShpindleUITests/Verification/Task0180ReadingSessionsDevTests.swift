// Purpose: Task 0180 — a real read in the simulator against the Shpindex dev
// server: sign in as e2e-a, download a book from the Shpindex library, read
// with page turns, background and foreground, use the status picker, leave the
// reader. Then the sessions must be on the server (`GET /v1/sessions`) with sane
// durations and progressions, and the picked status on the book. Two more tests
// (no server) check a book finishes at its end, without a prompt: a local PDF and a short EPUB.
//
// The dev test is opt-in: it runs only when the runner gets TEST_RUNNER_SHPINDEX_URL,
// TEST_RUNNER_E2E_A_USER, TEST_RUNNER_E2E_A_PASSWORD and TEST_RUNNER_E2E_A_TOKEN.
// It takes about four minutes of reading on purpose (sessions under 60 s are
// not recorded). Never put credentials in the repo.

import XCTest

@MainActor
final class Task0180ReadingSessionsDevTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment

    func testARealReadReachesTheDevServer() async throws {
        guard let server = env["SHPINDEX_URL"], let user = env["E2E_A_USER"],
              let password = env["E2E_A_PASSWORD"], let token = env["E2E_A_TOKEN"],
              !server.isEmpty, !user.isEmpty, !password.isEmpty, !token.isEmpty else {
            throw XCTSkip("needs the shpindex dev credentials")
        }
        continueAfterFailure = false
        let started = Date().addingTimeInterval(-5)
        let app = launchApp(seed: .empty)

        // Sign in.
        let settings = app.buttons[AccessibilityID.settingsToolbarButton]
        XCTAssertTrue(settings.waitForHittable(timeout: 10))
        settings.tap()
        let account = app.descendants(matching: .any)["settingsShpindexAccount"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        account.tap()
        let serverField = app.textFields["Server URL (https://)"]
        let syncNow = app.buttons["Sync Now"]
        // A simulator that ran this before keeps the sign-in.
        if !syncNow.waitForExistence(timeout: 3) {
            XCTAssertTrue(serverField.waitForExistence(timeout: 5))
            serverField.tap(); serverField.typeText(server)
            app.textFields["Username"].tap(); app.textFields["Username"].typeText(user)
            app.secureTextFields["Password"].tap(); app.secureTextFields["Password"].typeText(password)
            app.buttons["Sign In"].tap()
            let reset = app.buttons["Reset Sync"]
            if reset.waitForExistence(timeout: 5) { reset.tap() }
        }
        XCTAssertTrue(app.buttons["Sync Now"].waitForExistence(timeout: 20), "signed in")
        app.navigationBars.buttons.firstMatch.tap()
        let done = app.buttons["Done"].firstMatch
        if done.waitForHittable(timeout: 5) { done.tap() }

        // Download and open the first book of e2e-a's library.
        let library = app.buttons[AccessibilityID.shpindexLibraryButton]
        XCTAssertTrue(library.waitForHittable(timeout: 10))
        library.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'shpindexBookRow-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "e2e-a needs a book on dev")
        row.tap()
        let back = app.buttons[AccessibilityID.readerBackButton]
        // The reader opens with its chrome hidden: wait for the page itself.
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 60), "the book downloads and opens")
        try await pause(3)

        // Session 1: about 80 s of page turns, then background.
        try await read(app, turns: 8, every: 10)
        XCUIDevice.shared.press(.home)
        try await pause(5)
        app.activate()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))

        // Session 2: read on, check the status picker, jump to the end.
        try await read(app, turns: 7, every: 10)
        showChrome(app)
        app.buttons["readerMoreButton"].tap()
        // The popover's identifier covers its rows' identifiers: find the row by label.
        let details = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Book details'")).firstMatch
        XCTAssertTrue(details.waitForHittable(timeout: 5))
        details.tap()
        // The sheet's identifier covers the picker's: find it by label, read its value.
        let status = app.buttons["Reading status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        let markedReading = try await waitFor { statusValue(status).contains("Reading") }
        XCTAssertTrue(markedReading, "first open marks the book reading, got \(statusValue(status))")
        status.tap()
        app.buttons["Did not finish"].tap()
        let pickedDNF = try await waitFor { statusValue(status).contains("Did not finish") }
        XCTAssertTrue(pickedDNF)
        status.tap()
        app.buttons["Reading"].tap()
        let pickedReading = try await waitFor { statusValue(status).contains("Reading") }
        XCTAssertTrue(pickedReading)
        attach(app, "book-details-status")
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(status.waitForNonExistence(timeout: 5))

        // Leave the reader: the session closes and the sync pushes it.
        showChrome(app)
        XCTAssertTrue(back.waitForHittable(timeout: 5))
        back.tap()
        try await pause(12)

        // On the server.
        let sessions = try await get(server, token, "/v1/sessions?from=\(Self.wire(started))&limit=500")["sessions"] as? [[String: Any]] ?? []
        XCTAssertGreaterThanOrEqual(sessions.count, 2, "sessions on dev: \(sessions)")
        for session in sessions {
            let duration = (session["duration_s"] as? NSNumber)?.intValue ?? 0
            XCTAssertTrue((60...600).contains(duration), "duration \(duration)")
            for key in ["start_progression", "end_progression"] {
                let value = (session[key] as? NSNumber)?.doubleValue ?? -1
                XCTAssertTrue((0...1).contains(value), "\(key) \(value)")
            }
        }
        let last = try XCTUnwrap(sessions.last)
        let bookId = try XCTUnwrap(last["book_id"] as? String)
        let book = try await get(server, token, "/v1/books/\(bookId)")
        XCTAssertEqual(book["status"] as? String, "reading", "the picker's last choice")
        XCTAssertNotNil(book["started_at"] as? String)
        print("TASK0180 sessions: \(sessions.map { [$0["id"] ?? "", $0["duration_s"] ?? "", $0["start_progression"] ?? "", $0["end_progression"] ?? "", $0["pages"] ?? ""] })")
        print("TASK0180 book status: \(book["status"] ?? "nil") started \(book["started_at"] ?? "nil") finished \(book["finished_at"] ?? "nil")")
        // Leave e2e-a's shared book as it was (no status).
        _ = try await send(server, token, "PATCH", "/v1/books/\(bookId)", ["status": NSNull()])
    }

    /// Task 0197: no prompt; a book is finished when its end is reached. A local 6-page PDF
    /// (no server): reading, then the last page, finishes it.
    func testPDFFinishesOnItsLastPageWithoutAPrompt() async throws {
        continueAfterFailure = false
        let app = launchApp(seed: .empty)
        app.open(try XCTUnwrap(URL(string: "shpindle-debug://seed?fixture=multi-page-pdf")))
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 30))
        card.tap()
        XCTAssertTrue(app.descendants(matching: .any)["pdfReaderContainer"].firstMatch.waitForExistence(timeout: 20))
        try await pause(2)

        // This PDF scrolls continuously: swipe through it.
        app.swipeUp()
        try await pause(1.5)
        let before = try await detailsStatus(app)
        XCTAssertEqual(before, "Reading", "not finished before the last page")
        for _ in 0..<10 { app.swipeUp(velocity: .fast); try await pause(1) }
        try await pause(1.5)
        XCTAssertFalse(app.buttons["finishPrompt.finish"].exists, "no prompt")
        XCTAssertFalse(app.staticTexts["Mark as finished?"].exists, "no prompt")
        attach(app, "pdf-last-page")
        let after = try await detailsStatus(app)
        XCTAssertEqual(after, "Finished", "finished on the last page")
    }

    /// Task 0197: a short two-chapter EPUB (each chapter about a screen) becomes finished on
    /// its last screen and not before; no prompt.
    func testShortEPUBFinishesOnItsLastScreenWithoutAPrompt() async throws {
        continueAfterFailure = false
        let app = launchApp(seed: .empty)
        app.open(try XCTUnwrap(URL(string: "shpindle-debug://seed?fixture=mini-epub3")))
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 30))
        card.tap()
        try await pause(4)

        let first = try await detailsStatus(app)
        XCTAssertEqual(first, "Reading", "not finished on the first screen")
        var turns = 0
        var status = "Reading"
        while status != "Finished", turns < 6 {
            app.swipeLeft()
            try await pause(2)
            turns += 1
            XCTAssertFalse(app.staticTexts["Mark as finished?"].exists, "no prompt")
            status = try await detailsStatus(app)
        }
        XCTAssertEqual(status, "Finished", "finished by the last screen")
        attach(app, "epub-finished")
    }

    // MARK: - Helpers

    private func read(_ app: XCUIApplication, turns: Int, every seconds: TimeInterval) async throws {
        for _ in 0..<turns {
            try await pause(seconds)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
    }

    /// Opens Book details from the reader and reads the status picker, then closes it.
    private func detailsStatus(_ app: XCUIApplication) async throws -> String {
        showChrome(app)
        app.buttons["readerMoreButton"].tap()
        let details = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Book details'")).firstMatch
        XCTAssertTrue(details.waitForHittable(timeout: 5))
        details.tap()
        let status = app.buttons["Reading status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        try await pause(1)
        let value = statusValue(status)
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(status.waitForNonExistence(timeout: 5))
        return value
    }

    private func statusValue(_ element: XCUIElement) -> String {
        (element.value as? String) ?? element.label
    }

    private func showChrome(_ app: XCUIApplication) {
        let more = app.buttons["readerMoreButton"]
        if more.isHittable { return }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        _ = more.waitForHittable(timeout: 5)
    }

    /// Real reading time: this test measures sessions on the wall clock.
    private func pause(_ seconds: TimeInterval) async throws {
        try await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    private func waitFor(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<20 {
            if condition() { return true }
            try await pause(0.5)
        }
        return condition()
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private static func wire(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private func send(
        _ server: String, _ token: String, _ method: String, _ path: String, _ body: [String: Any]
    ) async throws -> Int {
        let url = try XCTUnwrap(URL(string: server.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path))
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    private func get(_ server: String, _ token: String, _ path: String) async throws -> [String: Any] {
        let url = try XCTUnwrap(URL(string: server.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path))
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.data(for: request)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
