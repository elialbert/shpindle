// Purpose: Configurable app launch helper for XCUITest.
// Provides typed API for seed state, color scheme, dynamic type, and feature flags.
// Includes XCUIElement wait extensions for anti-flake compliance.
//
// Key decisions:
// - Launch arguments map to the flags defined in WI-UI-0 (ShpindleApp).
// - Wait extensions use NSPredicate expectations, never Thread.sleep().
// - Default timeout is 5 seconds for existence, 5 seconds for hittable.
//
// @coordinates-with: ShpindleApp.swift (launch argument handling)

import XCTest

// MARK: - Seed State

/// Database seed state for test launches.
enum TestSeedState {
    /// Empty database (no books).
    case empty
    /// Pre-populated with fixture books.
    case books
    /// Two EPUBs with real backing files — for tests that need two
    /// distinct *openable* books (Feature #37 per-book-settings isolation).
    /// Bug #209 / GH #804.
    case twoBooks
    /// Single real, openable EPUB (`mini-epub3.epub`) — for EPUB reader
    /// verification tests. Bug #214 / GH #834: the `.books` EPUB fixtures
    /// are metadata-only (no backing file) and never open.
    case epubFixture
    /// Bug #1561 / Feature #85: the synthetic `multi-chapter-epub` (4 viewport-tall
    /// chapters), seeded as a real openable EPUB so an XCUITest can drive a REAL
    /// cross-chapter scroll in the legacy #71 continuous-stitch path.
    case multiChapterEPUB
    /// Keep existing database state (no seeding). For relaunch tests.
    case keepExisting
    /// Corrupted database (triggers init error screen).
    case corruptDB

    /// Launch argument flag.
    var launchArgument: String {
        switch self {
        case .empty: return "--seed-empty"
        case .books: return "--seed-books"
        case .twoBooks: return "--seed-two-books"
        case .epubFixture: return "--seed-epub-fixture"
        case .multiChapterEPUB: return "--seed-multi-chapter-epub"
        case .keepExisting: return "--uitesting-no-seed"
        case .corruptDB: return "--seed-corrupt-db"
        }
    }
}

// MARK: - Color Scheme

/// Color scheme override for test launches.
enum TestColorScheme {
    /// Light mode.
    case light
    /// Dark mode.
    case dark
    /// System default (no override).
    case system

    /// Launch argument flag, or nil for system default.
    var launchArgument: String? {
        switch self {
        case .light: return "--force-light"
        case .dark: return "--force-dark"
        case .system: return nil
        }
    }
}

// MARK: - Dynamic Type

/// Dynamic Type size override for test launches.
enum TestDynamicType {
    /// Extra small text.
    case xSmall
    /// System default (no override).
    case `default`
    /// Triple extra large text.
    case xxxLarge
    /// Largest accessibility size (accessibilityExtraExtraExtraLarge).
    case ax5

    /// Launch argument flag, or nil for default.
    var launchArgument: String? {
        switch self {
        case .xSmall: return "--dynamic-type-XS"
        case .default: return nil
        case .xxxLarge: return "--dynamic-type-XXXL"
        case .ax5: return "--dynamic-type-AX5"
        }
    }
}

// MARK: - Reader HUD

/// Books open with the reader HUD hidden. Waits for the page, then taps it as a
/// reader does until the HUD is up. Returns `false` if no page or HUD appears.
///
/// Pass `point` when the middle of the page holds something with its own tap.
@MainActor
@discardableResult
func showReaderHUD(
    in app: XCUIApplication,
    at point: CGVector = CGVector(dx: 0.5, dy: 0.5),
    timeout: TimeInterval = 30
) -> Bool {
    let back = app.buttons[AccessibilityID.readerBackButton]
    let epubText = app.webViews.staticTexts.firstMatch
    let pdfPage = app.descendants(matching: .any)[AccessibilityID.pdfReaderContainer].firstMatch
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        // Not `back.isHittable`: it fails the test ("Failed to determine hittability")
        // when the HUD fades or the app is too busy to be snapshotted mid-query.
        // An existing button means the HUD is coming up (or going): wait on it
        // rather than tap, which would toggle it off.
        if back.exists, back.waitForHittable(timeout: 3) { return true }
        if epubText.exists || pdfPage.exists {
            app.coordinate(withNormalizedOffset: point).tap()
            // Long enough that a slow HUD is not toggled off by the next tap.
            if back.waitForHittable(timeout: 3) { return true }
        } else {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
    } while Date() < deadline
    return false
}

// MARK: - Launch Helper

/// Namespace for app launch utilities.
/// Callers can use either `LaunchHelper.launchApp()` or the free `launchApp()` function.
enum LaunchHelper {
    /// Launches the app with configurable test arguments.
    @discardableResult
    static func launchApp(
        seed: TestSeedState = .books,
        colorScheme: TestColorScheme = .system,
        dynamicType: TestDynamicType = .default,
        reduceMotion: Bool = false,
        resetPreferences: Bool = true,
        extraLaunchArguments: [String] = [],
        extraLaunchEnvironment: [String: String] = [:]
    ) -> XCUIApplication {
        ShpindleUITests_launchApp(
            seed: seed,
            colorScheme: colorScheme,
            dynamicType: dynamicType,
            reduceMotion: reduceMotion,
            resetPreferences: resetPreferences,
            extraLaunchArguments: extraLaunchArguments,
            extraLaunchEnvironment: extraLaunchEnvironment
        )
    }
}

/// Launches the app with configurable test arguments.
///
/// - Parameters:
///   - seed: Database seed state (default: `.books`).
///   - colorScheme: Color scheme override (default: `.system`).
///   - dynamicType: Dynamic Type size override (default: `.default`).
///   - reduceMotion: Whether to simulate reduce motion (default: `false`).
///   - resetPreferences: Wipe known UserDefaults keys before seeding
///     (default: `false`). Bug #152 / GH #426 — opt in for tests
///     that need clean preferences.
///   - extraLaunchArguments: Additional launch args appended verbatim
///     after the helper-controlled flags. Feature #45 WI-4c — gives
///     verification tests an escape hatch for arg combinations the
///     standard helper doesn't model (e.g.
///     `--reader-default-layout=paged` to select the layout before opening the reader).
/// - Returns: The launched `XCUIApplication` instance.
@discardableResult
func ShpindleUITests_launchApp(
    seed: TestSeedState = .books,
    colorScheme: TestColorScheme = .system,
    dynamicType: TestDynamicType = .default,
    reduceMotion: Bool = false,
    resetPreferences: Bool = true,
    extraLaunchArguments: [String] = [],
    extraLaunchEnvironment: [String: String] = [:]
) -> XCUIApplication {
    let app = XCUIApplication()

    var args: [String] = ["--uitesting"]
    args.append(seed.launchArgument)

    if let colorArg = colorScheme.launchArgument {
        args.append(colorArg)
    }

    if let typeArg = dynamicType.launchArgument {
        args.append(typeArg)
    }

    if reduceMotion {
        args.append("--reduce-motion")
    }

    if resetPreferences {
        args.append("--reset-preferences")
    }

    args.append(contentsOf: extraLaunchArguments)


    app.launchArguments = args
    app.launchEnvironment.merge(extraLaunchEnvironment) { _, new in new }
    app.launch()

    return app
}

/// Convenience alias — use `launchApp()` or `LaunchHelper.launchApp()` interchangeably.
@discardableResult
func launchApp(
    seed: TestSeedState = .books,
    colorScheme: TestColorScheme = .system,
    dynamicType: TestDynamicType = .default,
    reduceMotion: Bool = false,
    resetPreferences: Bool = true,
    extraLaunchArguments: [String] = [],
    extraLaunchEnvironment: [String: String] = [:]
) -> XCUIApplication {
    ShpindleUITests_launchApp(
        seed: seed,
        colorScheme: colorScheme,
        dynamicType: dynamicType,
        reduceMotion: reduceMotion,
        resetPreferences: resetPreferences,
        extraLaunchArguments: extraLaunchArguments,
        extraLaunchEnvironment: extraLaunchEnvironment
    )
}

// MARK: - Book Navigation Helpers

/// Taps a book in the library by title, independent of grid/list mode.
/// Scrolls down if the book is not initially visible (LazyVGrid only loads visible elements).
@MainActor
func tapBook(titled title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let predicate = NSPredicate(format: "label CONTAINS[cd] %@", title)
    let scrollTarget = app.scrollViews.firstMatch

    // Try up to 6 scroll attempts for lazy-loaded elements
    for _ in 0..<6 {
        let button = app.buttons.matching(predicate).firstMatch
        if button.exists {
            button.tap()
            return
        }
        // Scroll down to load more elements
        if scrollTarget.exists {
            scrollTarget.swipeUp()
        } else {
            app.swipeUp()
        }
    }

    XCTFail("Could not find book '\(title)' in library", file: file, line: line)
}

/// Taps the first available book in the library, independent of grid/list mode.
@MainActor
func tapFirstBook(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    // Grid mode: buttons with bookCard_ prefix
    let cardPredicate = NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
    let card = app.buttons.matching(cardPredicate).firstMatch
    if card.waitForExistence(timeout: 5) {
        card.tap()
        return
    }
    // List mode: buttons with bookRow_ prefix
    let rowPredicate = NSPredicate(format: "identifier BEGINSWITH 'bookRow_'")
    let row = app.buttons.matching(rowPredicate).firstMatch
    if row.waitForExistence(timeout: 3) {
        row.tap()
        return
    }
    // Last resort: cells
    let cell = app.cells.firstMatch
    if cell.waitForExistence(timeout: 3) {
        cell.tap()
        return
    }
    XCTFail("Could not find any book in library", file: file, line: line)
}

// MARK: - XCUIElement Wait Extensions

extension XCUIElement {
    /// Waits for the element to become hittable (exists, visible, and enabled).
    ///
    /// Uses NSPredicate expectation instead of sleep for anti-flake compliance.
    ///
    /// - Parameter timeout: Maximum time to wait in seconds (default: 5).
    /// - Returns: `true` if the element became hittable within the timeout.
    func waitForHittable(timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "isHittable == true")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: self)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Readium schedules a delayed line fit after a viewport change.
    func waitForSettledReaderFrame(timeout: TimeInterval = 10) -> Bool {
        var previousFrame = CGRect.zero
        var lastChange = ProcessInfo.processInfo.systemUptime
        let predicate = NSPredicate { _, _ in
            let currentFrame = self.frame
            let now = ProcessInfo.processInfo.systemUptime
            if currentFrame.isEmpty || currentFrame != previousFrame {
                previousFrame = currentFrame
                lastChange = now
            }
            // Allow the 600 ms delayed fit to run before accepting the frame.
            return now - lastChange >= 1
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Waits for the element to no longer exist.
    ///
    /// Useful for verifying dismissal of alerts, sheets, and overlays.
    ///
    /// - Parameter timeout: Maximum time to wait in seconds (default: 5).
    /// - Returns: `true` if the element disappeared within the timeout.
    func waitForDisappearance(timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "exists == false")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: self)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}

// MARK: - Library Nav Bar / More Menu Helpers

/// Opens the trailing More ("…") menu in `LibraryNavBar`.
@MainActor
func openLibraryMoreMenu(
    in app: XCUIApplication,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    let moreButton = app.buttons[AccessibilityID.libraryMoreMenuButton]
    XCTAssertTrue(
        moreButton.waitForHittable(timeout: 5),
        "Library More menu button should be hittable",
        file: file, line: line
    )
    moreButton.tap()
}

/// Returns the view-mode action inside the open Library More menu
/// (`"List View"` when in grid mode, `"Grid View"` when in list mode).
@MainActor
func libraryViewModeMenuButton(in app: XCUIApplication) -> XCUIElement {
    let byID = app.buttons[AccessibilityID.viewModeToggle]
    if byID.waitForExistence(timeout: 2) {
        return byID
    }
    let predicate = NSPredicate(format: "label == 'List View' OR label == 'Grid View'")
    return app.buttons.matching(predicate).firstMatch
}

/// Returns the Import Books action inside the open Library More menu.
@MainActor
func libraryImportBooksMenuButton(in app: XCUIApplication) -> XCUIElement {
    let byID = app.buttons[AccessibilityID.importBooksToolbarButton]
    if byID.waitForExistence(timeout: 2) {
        return byID
    }
    return app.buttons["Import Books"]
}

/// Dismisses an open SwiftUI `Menu` popup by tapping outside it.
@MainActor
func dismissLibraryMoreMenu(in app: XCUIApplication) {
    let dismissRegion = app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
    dismissRegion.tap()
}

/// Switches the library to list mode via the More menu if currently in grid mode.
@MainActor
func ensureLibraryListMode(
    in app: XCUIApplication,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    openLibraryMoreMenu(in: app, file: file, line: line)
    let toggle = libraryViewModeMenuButton(in: app)
    XCTAssertTrue(
        toggle.waitForHittable(timeout: 3),
        "View mode item should be hittable inside More menu",
        file: file, line: line
    )
    if toggle.label == "List View" {
        toggle.tap()
        _ = toggle.waitForDisappearance(timeout: 3)
    } else {
        dismissLibraryMoreMenu(in: app)
    }
}

/// Switches the library to grid mode via the More menu if currently in list mode.
@MainActor
func ensureLibraryGridMode(
    in app: XCUIApplication,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    openLibraryMoreMenu(in: app, file: file, line: line)
    let toggle = libraryViewModeMenuButton(in: app)
    XCTAssertTrue(
        toggle.waitForHittable(timeout: 3),
        "View mode item should be hittable inside More menu",
        file: file, line: line
    )
    if toggle.label == "Grid View" {
        toggle.tap()
        _ = toggle.waitForDisappearance(timeout: 3)
    } else {
        dismissLibraryMoreMenu(in: app)
    }
}
