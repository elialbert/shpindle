// Purpose: Task 0047 — reopening a book lands on the page it was left on.
// Open A, turn pages, library, open B, library, reopen A; three times.
//
// Pages are compared as pixels: the web view's accessibility frames do not
// follow Readium's scripted column scroll.

import XCTest

@MainActor
final class Task0047ReopenPageTests: XCTestCase {
    /// 21 pt: its line pitch leaves most of a line over on an iPhone 17 page, so the
    /// line fit changes the page height enough to change the chapter's page count.
    private static let typography = "<" + Data(#"{"fontSize":21,"lineSpacing":1.5}"#.utf8)
        .map { String(format: "%02x", $0) }.joined() + ">"

    func testReopenedEPUBShowsThePageItWasLeftOn() throws {
        continueAfterFailure = false
        let app = launchApp(
            seed: .twoBooks, resetPreferences: true,
            extraLaunchArguments: [
                readerHUDAsShippedArgument, "--long-chapter-fixture",
                "-readerTypography", Self.typography,
            ]
        )

        open("Multi-Chapter", in: app)
        var page = try settledPage()
        for cycle in 1...3 {
            for _ in 0..<2 {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
                let next = try settledPage()
                XCTAssertFalse(next.matches(page), "cycle \(cycle): the tap did not turn the page")
                page = next
            }

            returnToLibrary(app)
            open("Mini EPUB", in: app)
            _ = try settledPage()
            returnToLibrary(app)
            open("Multi-Chapter", in: app)

            let reopened = try settledPage()
            if !reopened.matches(page) {
                attach(page, named: "left-\(cycle)")
                attach(reopened, named: "reopened-\(cycle)")
                XCTFail("cycle \(cycle): reopened on another page")
            }
        }
    }

    private func open(_ title: String, in app: XCUIApplication) {
        tapBook(titled: title, in: app)
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30), title)
    }

    private func returnToLibrary(_ app: XCUIApplication) {
        let back = app.buttons[AccessibilityID.readerBackButton]
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(back.waitForHittable(timeout: 10))
        back.tap()
        XCTAssertTrue(back.waitForDisappearance(timeout: 10))
    }

    /// The page once it has stayed the same for two seconds (restore and the
    /// line fit both run after the page first appears).
    private func settledPage() throws -> PagePixels {
        var last = try PagePixels.capture()
        var stableSince = Date()
        let deadline = Date().addingTimeInterval(45)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            let page = try PagePixels.capture()
            if !page.matches(last) {
                last = page
                stableSince = Date()
            } else if page.hasInk, Date().timeIntervalSince(stableSince) >= 2 {
                return page
            }
        }
        attach(last, named: "unsettled")
        XCTFail("The page never settled, ink=\(last.hasInk)")
        return last
    }

    private func attach(_ page: PagePixels, named name: String) {
        let attachment = XCTAttachment(image: page.image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// The text area of a screenshot (status bar and bottom readout cropped off).
private struct PagePixels {
    let image: UIImage
    private let gray: [UInt8]

    @MainActor
    static func capture() throws -> PagePixels {
        let full = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let area = CGRect(x: 0, y: full.height * 12 / 100, width: full.width, height: full.height * 76 / 100)
        let crop = try XCTUnwrap(full.cropping(to: area))
        var gray = [UInt8](repeating: 0, count: crop.width * crop.height)
        try gray.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: crop.width, height: crop.height,
                bitsPerComponent: 8, bytesPerRow: crop.width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        }
        return PagePixels(image: UIImage(cgImage: crop), gray: gray)
    }

    /// Not a blank or still-loading page.
    var hasInk: Bool {
        guard let first = gray.first else { return false }
        return gray.lazy.filter { abs(Int($0) - Int(first)) > 64 }.count > gray.count / 200
    }

    func matches(_ other: PagePixels) -> Bool {
        guard gray.count == other.gray.count else { return false }
        let differing = zip(gray, other.gray).lazy.filter { abs(Int($0) - Int($1)) > 48 }.count
        return differing < gray.count / 1000
    }
}
