// Task 0068: Display settings rows follow the READER theme, not the system
// appearance. Regression: with the system in light mode and the reader in
// Dark, section rows rendered as white cards (cream text on white).
//
// The check samples a screenshot pixel inside the "Custom Background" row
// card (between its label and its switch) and asserts its luminance matches
// the theme family.

import XCTest

@MainActor
final class ReaderSettingsRowThemeTests: XCTestCase {
    private func openSettings(_ app: XCUIApplication) {
        tapFirstBook(in: app)
        XCTAssertTrue(showReaderHUD(in: app), "Reader should show its HUD on a tap")
        let settingsButton = app.buttons[AccessibilityID.readerSettingsButton]
        XCTAssertTrue(settingsButton.waitForHittable(timeout: 10))
        settingsButton.tap()
        XCTAssertTrue(app.otherElements[AccessibilityID.readerSettingsPanel].waitForExistence(timeout: 5))
    }

    /// Luminance (0...1) of the row card behind the Custom Background switch.
    private func rowCardLuminance(_ app: XCUIApplication) -> CGFloat? {
        let toggle = app.switches["Custom background"]
        guard toggle.waitForExistence(timeout: 5) else { return nil }
        // Let the theme change settle: the row must be on screen and hittable.
        guard toggle.waitForHittable(timeout: 5) else { return nil }
        let shot = app.screenshot().image
        guard let cg = shot.cgImage else { return nil }
        let scale = CGFloat(cg.width) / app.frame.width
        // The switch element spans the whole row. Sample ~70% across it: right of
        // the label text, left of the switch, so the pixel is bare card fill.
        let sampleX = toggle.frame.minX + toggle.frame.width * 0.7
        let point = CGPoint(x: sampleX * scale, y: toggle.frame.midY * scale)
        guard let cropped = cg.cropping(to: CGRect(x: point.x, y: point.y, width: 1, height: 1)) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(
            data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (0.2126 * CGFloat(px[0]) + 0.7152 * CGFloat(px[1]) + 0.0722 * CGFloat(px[2])) / 255
    }

    /// Waits until the theme button reports selected (the tap has been applied).
    private func expectSelected(_ button: XCUIElement) {
        let selected = NSPredicate(format: "isSelected == true")
        let exp = XCTNSPredicateExpectation(predicate: selected, object: button)
        XCTAssertEqual(XCTWaiter().wait(for: [exp], timeout: 5), .completed, "\(button.label) never became selected")
    }

    func testDarkThemeRowsAreDarkWhileSystemIsLight() {
        let app = launchApp(seed: .epubFixture, colorScheme: .light, resetPreferences: true)
        openSettings(app)
        let dark = app.buttons["Dark theme"]
        dark.tap()
        expectSelected(dark)
        let lum = rowCardLuminance(app)
        XCTAssertNotNil(lum, "Could not sample the Custom Background row")
        XCTAssertLessThan(lum ?? 1, 0.3, "Dark-theme row card must be dark even with a light system appearance")
    }

    func testPaperThemeRowsAreLightWhileSystemIsDark() {
        let app = launchApp(seed: .epubFixture, colorScheme: .dark, resetPreferences: true)
        openSettings(app)
        let paper = app.buttons["Paper theme"]
        paper.tap()
        expectSelected(paper)
        let lum = rowCardLuminance(app)
        XCTAssertNotNil(lum, "Could not sample the Custom Background row")
        XCTAssertGreaterThan(lum ?? 0, 0.7, "Paper-theme row card must be light even with a dark system appearance")
    }
}
