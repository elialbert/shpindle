import XCTest

@MainActor
final class Task0022OverlayDismissTests: XCTestCase {
    /// The app's ReaderRenderRecorder log (DEBUG): its `settled` line says the
    /// page stopped changing, so waits are on that event, not on elapsed time.
    private var renderLog: URL?

    private func launchRecordingApp(
        seed: TestSeedState = .multiChapterEPUB, extraLaunchArguments: [String] = []
    ) -> XCUIApplication {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("task0022-\(UUID().uuidString).jsonl")
        renderLog = url
        return launchApp(
            seed: seed, resetPreferences: true, extraLaunchArguments: extraLaunchArguments,
            extraLaunchEnvironment: ["SHPINDLE_RENDER_LOG": url.path]
        )
    }

    override func tearDown() async throws {
        if let renderLog { try? FileManager.default.removeItem(at: renderLog) }
    }

    /// Waits until the recorder's newest line is `settled`.
    private func waitForReaderSettled(timeout: TimeInterval = 30) -> Bool {
        guard let renderLog else { return false }
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let text = try? String(contentsOf: renderLog, encoding: .utf8),
               // `mark` lines are timing breadcrumbs, not page changes, and the
               // recorder writes some ("location") just after `settled`.
               let last = text.split(separator: "\n").last(where: { !$0.contains("\"event\":\"mark\"") }),
               let event = try? JSONDecoder().decode(RenderEvent.self, from: Data(last.utf8)),
               event.event == "settled" {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        } while Date() < deadline
        return false
    }

    func testChromeOverlaysEPUBTextWithoutMovingIt() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launchRecordingApp()
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 20))
        card.tap()

        let back = app.buttons[AccessibilityID.readerBackButton]
        let display = app.buttons[AccessibilityID.readerSettingsButton]
        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 45))
        XCTAssertTrue(webView.staticTexts.firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(waitForReaderSettled(), "the reader never settled")
        XCTAssertFalse(back.exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(display.waitForHittable(timeout: 10))
        XCTAssertGreaterThan(webView.frame.height, app.frame.height * 0.8,
                             "Portrait text should use nearly the full screen")
        assertChromeOverlaysFullHeightPage(app: app, webView: webView, portrait: true)

        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        for (theme, screenshot) in [("Paper", "paper-shown"), ("Sepia", "light-sepia-shown"), ("Dark", "dark-shown")] {
            display.tap()
            let swatch = app.buttons["\(theme) theme"]
            XCTAssertTrue(swatch.waitForHittable(timeout: 5))
            swatch.tap()
            app.buttons["sheetCloseButton"].tap()
            XCTAssertTrue(swatch.waitForDisappearance(timeout: 10))
            if !back.exists { center.tap() }
            XCTAssertTrue(display.waitForHittable(timeout: 10))
            XCTAssertTrue(webView.staticTexts.firstMatch.waitForExistence(timeout: 10))
            attachScreenshot(named: screenshot)
        }

        assertChromeToggleKeepsTextStill(app: app, webView: webView, orientation: "portrait")

        XCUIDevice.shared.orientation = .landscapeLeft
        let landscape = NSPredicate { _, _ in
            webView.frame.width > webView.frame.height
        }
        wait(for: [XCTNSPredicateExpectation(predicate: landscape, object: nil)], timeout: 15)
        XCTAssertTrue(display.waitForHittable(timeout: 10))
        XCTAssertTrue(waitForReaderSettled(), "the reader never settled")
        assertChromeOverlaysFullHeightPage(app: app, webView: webView, portrait: false)
        assertChromeToggleKeepsTextStill(app: app, webView: webView, orientation: "landscape")
    }

    private func assertChromeOverlaysFullHeightPage(
        app: XCUIApplication, webView: XCUIElement, portrait: Bool
    ) {
        let back = app.buttons[AccessibilityID.readerBackButton]
        let statusBar = app.statusBars.firstMatch
        let statusBarMaxY = statusBar.exists ? statusBar.frame.maxY : 0
        // XCUI does not expose the status bar on all simulator OSes.
        XCTAssertGreaterThanOrEqual(back.frame.minY, max(statusBarMaxY, portrait ? 59 : 0))
        XCTAssertLessThan(webView.frame.minY, back.frame.maxY, "Top bar covers the page")
        let scrubber = app.descendants(matching: .any)["readingProgressScrubber"]
        XCTAssertTrue(scrubber.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(webView.frame.maxY, scrubber.frame.minY, "Bottom bar covers the page")
        // Home indicator safe area (34 / 21), the 18pt reading margin and at
        // most one line of whole-line fit.
        let bottomGap = app.frame.maxY - webView.frame.maxY
        XCTAssertLessThanOrEqual(bottomGap, (portrait ? 34 : 21) + 18 + 32)
    }

    private func assertChromeToggleKeepsTextStill(
        app: XCUIApplication, webView: XCUIElement, orientation: String
    ) {
        let back = app.buttons[AccessibilityID.readerBackButton]
        let display = app.buttons[AccessibilityID.readerSettingsButton]
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let firstText = webView.staticTexts.firstMatch
        XCTAssertTrue(firstText.waitForExistence(timeout: 15))
        XCTAssertTrue(waitForReaderSettled(), "the reader never settled")
        let shownViewport = webView.frame
        let shownTextFrame = firstText.frame
        let shownText = firstText.label
        XCTAssertTrue(shownViewport.intersects(shownTextFrame))
        let measurement = XCTAttachment(string: "Viewport in points: \(shownViewport)")
        measurement.name = "\(orientation)-viewport"
        measurement.lifetime = .keepAlways
        add(measurement)
        attachScreenshot(named: "\(orientation)-shown")

        center.tap()
        XCTAssertTrue(back.waitForDisappearance(timeout: 5))
        XCTAssertTrue(display.waitForDisappearance(timeout: 5))
        XCTAssertEqual(webView.frame, shownViewport)
        XCTAssertEqual(firstText.frame, shownTextFrame)
        XCTAssertEqual(firstText.label, shownText)
        attachScreenshot(named: "\(orientation)-hidden")

        center.tap()
        XCTAssertTrue(display.waitForHittable(timeout: 5))
        XCTAssertEqual(webView.frame, shownViewport)
        XCTAssertEqual(firstText.frame, shownTextFrame)
    }

    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testBookOpensWithHUDHiddenOnFirstOpenAndReopen() {
        continueAfterFailure = false
        let app = launchRecordingApp()
        let back = app.buttons[AccessibilityID.readerBackButton]
        let display = app.buttons[AccessibilityID.readerSettingsButton]
        for pass in ["first-open", "reopen"] {
            openFirstBook(app)
            XCTAssertFalse(back.exists, "\(pass): top bar starts hidden")
            XCTAssertFalse(display.exists, "\(pass): bottom bar starts hidden")
            attachScreenshot(named: "\(pass)-hud-hidden")

            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(back.waitForHittable(timeout: 5), "\(pass): a tap shows the HUD")
            XCTAssertTrue(display.waitForHittable(timeout: 5))
            back.tap()
        }
    }

    func testPDFOpensWithHUDHidden() throws {
        continueAfterFailure = false
        let app = launchApp(seed: .empty, resetPreferences: true)
        app.open(try XCTUnwrap(URL(string: "shpindle-debug://seed?fixture=multi-page-pdf")))
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        let back = app.buttons[AccessibilityID.readerBackButton]
        let page = app.descendants(matching: .any)["pdfReaderContainer"].firstMatch
        for pass in ["first-open", "reopen"] {
            XCTAssertTrue(card.waitForHittable(timeout: 20))
            card.tap()
            XCTAssertTrue(page.waitForExistence(timeout: 30))
            XCTAssertFalse(back.exists, "\(pass): HUD starts hidden")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(back.waitForHittable(timeout: 5), "\(pass): a tap shows the HUD")
            back.tap()
        }
    }

    func testDrawToolbarHidesWhileDrawingAndErasing() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launchRecordingApp()
        openFirstBook(app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let draw = app.buttons["readerDrawButton"]
        XCTAssertTrue(draw.waitForHittable(timeout: 10))
        draw.tap()
        let done = app.buttons["inkDoneButton"]
        let eraser = app.buttons["inkEraserButton"]
        XCTAssertTrue(done.waitForHittable(timeout: 10))
        XCTAssertFalse(app.buttons["inkToolbarPositionButton"].exists)
        XCTAssertGreaterThan(done.frame.minY, app.frame.midY, "Toolbar sits at the bottom")
        assertDrawToolbarFitsScreen(app)

        let webView = app.webViews.firstMatch
        let text = webView.staticTexts.firstMatch
        XCTAssertTrue(waitForReaderSettled(), "the reader never settled")
        let viewport = webView.frame
        let textFrame = text.frame
        let doneFrame = done.frame
        attachScreenshot(named: "draw-mode")

        for tool in ["stroke", "erase"] {
            if tool == "erase" { eraser.tap() }
            XCTAssertTrue(done.waitForHittable(timeout: 5))
            let idle = pixels(in: doneFrame, app: app)
            let during = holdTouchAndCapture(app, frame: doneFrame)
            XCTAssertNotEqual(during, idle, "\(tool): toolbar fades out while touching")
            XCTAssertTrue(done.waitForHittable(timeout: 5), "\(tool): toolbar returns on lift")
            XCTAssertEqual(done.frame, doneFrame)
            XCTAssertEqual(webView.frame, viewport)
            XCTAssertEqual(text.frame, textFrame)
        }
    }

    /// Drags across the upper page, holding the finger down long enough to
    /// capture `frame` mid-touch. XCTest runs the main queue while it waits.
    private func holdTouchAndCapture(_ app: XCUIApplication, frame: CGRect) -> Data? {
        var captured: Data?
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            MainActor.assumeIsolated {
                captured = self.pixels(in: frame, app: app)
                self.attachScreenshot(named: "draw-touch-down")
            }
        }
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.35))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 5)
        XCTAssertNotNil(captured, "Screenshot was taken during the touch")
        return captured
    }

    private func pixels(in frame: CGRect, app: XCUIApplication) -> Data? {
        let image = XCUIScreen.main.screenshot().image
        let scale = image.size.width * image.scale / app.frame.width
        let rect = frame.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        return image.cgImage?.cropping(to: rect).flatMap { UIImage(cgImage: $0).pngData() }
    }

    private func openFirstBook(_ app: XCUIApplication) {
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 20))
        card.tap()
        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 45))
        XCTAssertTrue(webView.staticTexts.firstMatch.waitForExistence(timeout: 45))
        XCTAssertTrue(waitForReaderSettled(), "the reader never settled")
    }

    private func assertDrawToolbarFitsScreen(_ app: XCUIApplication) {
        for id in ["inkColorSwatch_", "inkDoneButton"] {
            let button = app.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH %@", id)
            ).firstMatch
            XCTAssertTrue(button.isHittable)
            XCTAssertTrue(app.frame.contains(button.frame))
        }
    }

    /// The chapter file the recorder last saw on screen, nil while covered.
    private func shownChapter() -> String? {
        guard let renderLog, let text = try? String(contentsOf: renderLog, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n").reversed() {
            guard let event = try? JSONDecoder().decode(RenderEvent.self, from: Data(line.utf8)),
                  event.event == "page" else { continue }
            return event.covered == true ? nil : event.href
        }
        return nil
    }

    /// Waits until the recorder sees `chapter` on screen, then for it to settle.
    private func waitForChapter(_ chapter: String, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if shownChapter() == chapter { return waitForReaderSettled() }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        } while Date() < deadline
        return false
    }

    /// Task 0109: which page is up is read from the app's render recorder, not
    /// from the web view's accessibility tree. WebKit builds that tree out of
    /// process; under load it showed the old chapter for over 10 s after the
    /// turn was on screen. Each page of the fixture is its own chapter.
    func testPageGesturesWhileChromeIsVisible() {
        continueAfterFailure = false
        let app = launchRecordingApp(seed: .epubFixture, extraLaunchArguments: ["--link-history-fixture"])
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 20))
        card.tap()

        let chrome = app.buttons[AccessibilityID.readerBackButton]
        let start = "page0.xhtml"
        let next = "page1.xhtml"
        let leftEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5))
        let rightEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5))
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        XCTAssertTrue(app.webViews.staticTexts["History Start"].waitForExistence(timeout: 45))
        // The opening page can still be covered and restoring, where page
        // turns are dropped by design.
        XCTAssertTrue(waitForChapter(start, timeout: 30), "the reader never settled on the first page")
        XCTAssertFalse(chrome.exists)
        center.tap()
        XCTAssertTrue(chrome.waitForHittable(timeout: 5))

        // With the chrome up, an edge tap only hides it. Its disappearing shows
        // the tap was handled; settling shows nothing else followed.
        rightEdge.tap()
        XCTAssertTrue(chrome.waitForDisappearance(timeout: 5))
        XCTAssertTrue(waitForReaderSettled())
        XCTAssertEqual(shownChapter(), start)

        center.tap()
        XCTAssertTrue(chrome.waitForHittable(timeout: 5))
        rightEdge.press(forDuration: 0.05, thenDragTo: leftEdge, withVelocity: .fast, thenHoldForDuration: 0)
        // Task 0183: a swipe from the page turns it with the HUD up and leaves the HUD up.
        XCTAssertTrue(waitForChapter(next), "a swipe forward turns the page with the HUD up")
        XCTAssertTrue(chrome.isHittable)
        leftEdge.press(forDuration: 0.05, thenDragTo: rightEdge, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(waitForChapter(start), "a swipe back returns with the HUD up")
        XCTAssertTrue(chrome.isHittable)

        let link = app.webViews.links["Read Footnote 1"]
        XCTAssertTrue(link.exists)
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(chrome.waitForDisappearance(timeout: 5))
        XCTAssertTrue(waitForReaderSettled())
        XCTAssertEqual(shownChapter(), start)

        rightEdge.tap()
        XCTAssertTrue(waitForChapter(next), "a right-edge tap turns forward")
        XCTAssertFalse(chrome.exists)

        center.tap()
        XCTAssertTrue(chrome.waitForHittable(timeout: 5))
        leftEdge.tap()
        XCTAssertTrue(chrome.waitForDisappearance(timeout: 5))
        XCTAssertTrue(waitForReaderSettled())
        XCTAssertEqual(shownChapter(), next)

        leftEdge.tap()
        XCTAssertTrue(waitForChapter(start), "a left-edge tap turns back")
        XCTAssertFalse(chrome.exists)
    }
}
