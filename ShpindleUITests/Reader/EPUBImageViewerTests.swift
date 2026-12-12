import XCTest

@MainActor
final class EPUBImageViewerTests: XCTestCase {
    func testImageOpensZoomableViewerAndCloseReturnsToSamePage() throws {
        let app = openFixture()
        let image = app.webViews.images["Moon over mountain ridges"]
        XCTAssertTrue(image.waitForHittable(timeout: 10))
        image.tap()

        let close = app.buttons["epubImageViewerClose"]
        XCTAssertTrue(close.waitForHittable(timeout: 10))
        let viewerImage = app.images["epubViewerImage"]
        XCTAssertTrue(viewerImage.waitForHittable(timeout: 5))
        XCTAssertEqual(viewerImage.label, "Moon over mountain ridges")
        let fitted = viewerImage.frame
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "task-0046-viewer"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.doubleTap()
        assertFrame(of: viewerImage, matches: { $0.height > fitted.height * 2 })
        let beforePan = try XCTUnwrap(Self.horizontalOffset(of: viewerImage))
        center.press(
            forDuration: 0.05,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)),
            withVelocity: .slow,
            thenHoldForDuration: 0
        )
        let didPan = NSPredicate { _, _ in
            guard let offset = Self.horizontalOffset(of: viewerImage) else { return false }
            return abs(offset - beforePan) > 20
        }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: didPan, object: nil)], timeout: 5
        ), .completed)
        assertFrame(of: viewerImage, matches: { $0.height > fitted.height * 2 })
        center.doubleTap()
        assertFrame(of: viewerImage, matches: { abs($0.height - fitted.height) < 2 })

        viewerImage.pinch(withScale: 2, velocity: 1)
        assertFrame(of: viewerImage, matches: { $0.height > fitted.height * 1.2 })

        close.tap()
        XCTAssertTrue(close.waitForDisappearance(timeout: 5))
        XCTAssertTrue(image.waitForHittable(timeout: 5))
        XCTAssertTrue(app.buttons[AccessibilityID.readerBackButton].isHittable)
    }

    func testMarginTapsDismissVisibleHUD() {
        let app = openFixture()
        let webView = app.webViews.firstMatch
        let chrome = app.buttons[AccessibilityID.readerBackButton]
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.015, dy: 0.5)).tap()
        XCTAssertTrue(chrome.waitForDisappearance(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
        XCTAssertTrue(chrome.waitForHittable(timeout: 5))

        // Use the outer gutter of the bottom strip, below the page and clear of toolbar controls.
        let marginY = app.frame.maxY - 38
        XCTAssertGreaterThan(marginY, webView.frame.maxY)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 6, dy: marginY - app.frame.minY)).tap()
        XCTAssertTrue(chrome.waitForDisappearance(timeout: 5))
        XCTAssertFalse(app.buttons["epubImageViewerClose"].exists)
    }

    func testRightThirdOfImageTurnsPageWithHUDVisible() {
        let app = openFixture()
        let image = app.webViews.images["Moon over mountain ridges"]
        XCTAssertTrue(image.waitForHittable(timeout: 5))
        image.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.webViews.staticTexts["Image link destination."].waitForHittable(timeout: 10))
        XCTAssertFalse(app.buttons["epubImageViewerClose"].exists)
    }

    func testTextSelectionInkAndLinkedImageKeepTheirReaderActions() {
        let app = openFixture()
        let reader = app.webViews.firstMatch
        let text = reader.staticTexts["Tap this line for controls."]
        let image = reader.images["Moon over mountain ridges"]
        let chrome = app.buttons[AccessibilityID.readerBackButton]
        let close = app.buttons["epubImageViewerClose"]
        // Use a word in the reader's center tap zone. Readium left-aligns the fixture text.
        let centerOfText = text.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: 0.5))

        centerOfText.tap()
        XCTAssertTrue(chrome.waitForDisappearance(timeout: 5))
        centerOfText.tap()
        XCTAssertTrue(chrome.waitForHittable(timeout: 5))

        centerOfText.press(forDuration: 1.2)
        let selectionClose = app.buttons["selectionPopoverClose"]
        XCTAssertTrue(selectionClose.waitForHittable(timeout: 5))
        XCTAssertFalse(close.exists)
        selectionClose.tap()

        XCTAssertTrue(image.waitForHittable(timeout: 5))
        let frame = image.frame
        let imagePoint = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)
        )
        app.buttons["readerDrawButton"].tap()
        let inkDone = app.buttons["inkDoneButton"]
        XCTAssertTrue(inkDone.waitForHittable(timeout: 5))
        imagePoint.tap()
        XCTAssertTrue(inkDone.waitForHittable(timeout: 5))
        XCTAssertFalse(chrome.exists)
        XCTAssertFalse(close.exists)
        inkDone.tap()

        let link = reader.links["Linked thumbnail"]
        XCTAssertTrue(link.waitForHittable(timeout: 5))
        link.tap()
        XCTAssertTrue(reader.staticTexts["Image link destination."].waitForHittable(timeout: 10))
        XCTAssertFalse(close.exists)
    }

    private func openFixture() -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(
            seed: .epubFixture,
            resetPreferences: true,
            extraLaunchArguments: ["--image-viewer-fixture"]
        )
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 20))
        card.tap()
        XCTAssertTrue(app.webViews.staticTexts["Tap this line for controls."]
            .waitForHittable(timeout: 45))
        // Below the image, which has a tap of its own.
        XCTAssertTrue(showReaderHUD(in: app, at: CGVector(dx: 0.5, dy: 0.8)))
        XCTAssertTrue(app.webViews.firstMatch.waitForSettledReaderFrame())
        return app
    }

    private func assertFrame(of element: XCUIElement, matches: @escaping (CGRect) -> Bool) {
        let predicate = NSPredicate { _, _ in matches(element.frame) }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 5)
        XCTAssertEqual(result, .completed, "Unexpected image frame: \(element.frame)")
    }

    nonisolated private static func horizontalOffset(of image: XCUIElement) -> Double? {
        (image.value as? String).flatMap(Double.init)
    }
}
