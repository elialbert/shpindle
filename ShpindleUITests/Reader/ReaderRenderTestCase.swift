// Purpose: Shared driver for the reader render regression harness (task 0051):
// launches the app on the seeded render fixture and reads the log written by
// the app's `ReaderRenderRecorder`.
//
// Key decisions:
// - Each test has its own log file in the runner's temporary directory; the
//   simulator app can write to it.
// - Waits are predicate expectations on that file. No sleeps.
//
// @coordinates-with: ReaderRenderRecorder.swift, TestSeeder+ReaderRender.swift

import XCTest

/// One line of the recorder's log.
struct RenderEvent: Decodable, Equatable {
    struct Ink: Decodable, Equatable, Hashable {
        let id: String
        let href: String
        let progression: Double
    }

    let event: String
    /// A `mark` line's step name.
    let name: String?
    /// Milliseconds since the library tap.
    let sinceTap: Double?
    /// Seconds since the reader opened.
    let t: Double
    let covered: Bool?
    let restoring: Bool?
    let href: String?
    let page: Int?
    let pages: Int?
    /// Task 0239: a `page` line's points off the page boundary (0 when on a page).
    let slide: Double?
    /// Points by which the page's content is taller than the web view.
    let overflow: Double?
    let ink: [Ink]?
    let drawn: Int?
    let visible: Int?
    let removed: Int?
    let highlight: [Double]?
    let link: [Double]?
    let blank: [Double]?
    let drag: [Double]?
    /// Screen x of the left and right edge of the link on the page.
    let linkEdges: [Double]?
    /// Task 0166: an `aims` line's screen points of each requested word, in document order.
    let aims: [String: [[Double]]]?
    /// A `tts` line's UTF-16 offset into the text read aloud (task 0126).
    let offset: Int?
    /// A `tts` `start` line's UTF-16 length of the text read aloud.
    let length: Int?
    /// A `tts` `anchor` line's source of the page text (`page`, `element`,
    /// `none`), or a `followed` line's navigation (`text`, `progression`).
    let source: String?
    /// A `tts` check line's result: the start is the page's first words
    /// (`anchor`), or the spoken words are on the page (`followed`).
    let check: Bool?
    /// A `tts` check line's evidence (the page's first words, the start text).
    let detail: String?
    /// A `text` line's first characters at the top of the page (task 0127).
    let text: String?
    /// A `teammates` line's covered page text, one entry per teammate highlight (task 0135).
    let texts: [String]?
    /// A `teammates` line's flags: is each teammate badge the top-most thing at its centre (task 0164).
    let badges: [Bool]?
    /// A `teammates` line's flags: is each badge inside the viewport and clear of all text (task 0229).
    let badgesClear: [Bool]?
    /// A `teammates` line's flag: no two badges overlap (task 0229).
    let badgesApart: Bool?
    /// A `lowLight` line's computed colour of the page's first link (task 0152).
    let linkColor: String?
    /// A `lowLight` line's filter brightness of the page's first image (1 = none).
    let imageBrightness: Double?
    /// A `lowLight` line's filter brightness of the page's first highlight wash (1 = none, -1 = no highlight).
    let highlightBrightness: Double?
    /// A `tts` `utterance` line's `AVSpeechUtterance.rate` and the saved speed setting (task 0158).
    let rate: Double?
    let speed: Double?
    /// A `lowLight` line's document id: a reload gives the page a new one.
    let doc: String?
    /// Task 0224: a `lowLight` line's computed filter of each `rr-` fixture element, by id.
    let filters: [String: String]?
    /// Task 0205: a `memory` line's footprint and the reader objects still alive, by kind.
    let megabytes: Double?
    let live: [String: Int]?
}

/// A page as the reader shows it.
struct RenderPage: Hashable, CustomStringConvertible {
    let href: String
    let page: Int
    let pages: Int

    var description: String { "\(href) page \(page + 1)/\(pages)" }

    /// Whether this page is the one holding `progression` of its chapter. Same
    /// rounding as Readium's scroll snapping.
    func holds(_ progression: Double) -> Bool {
        page == min(pages - 1, Int((progression * Double(pages) + 0.002).rounded(.down)))
    }
}

/// How long the app waits for a restore before uncovering the page anyway.
let renderRevealFallbackSeconds = 80

extension Array where Element == RenderEvent {
    /// Whether the app uncovered the page through its restore fallback (the tests
    /// set it to `renderRevealFallbackSeconds`) rather than because the restore ended.
    var hitRestoreFallback: Bool {
        guard let uncovered = first(where: { $0.event == "page" && $0.covered == false })
        else { return false }
        return uncovered.restoring == true && uncovered.t >= Double(renderRevealFallbackSeconds) - 0.1
    }
}

extension RenderEvent {
    /// The page on screen, or nil when this line shows none to the user.
    var shownPage: RenderPage? {
        guard event == "page", covered == false, let href, let page, let pages else { return nil }
        return RenderPage(href: href, page: page, pages: pages)
    }
}

@MainActor
class ReaderRenderTestCase: XCTestCase {
    static let chapter = "chapter1.xhtml"

    var app: XCUIApplication!
    /// Extra environment for the app, set by a subclass before `launch`.
    var launchEnvironment: [String: String] = [:]
    /// Extra launch arguments for the app, set by a subclass before `launch`.
    var extraLaunchArguments: [String] = []
    private var logURL: URL!
    /// The portrait screen size, asked once: each query costs a UI snapshot.
    private(set) lazy var screen: CGSize = app.frame.size

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("render-\(UUID().uuidString).jsonl")
    }

    override func tearDown() async throws {
        if let testRun, testRun.failureCount > 0, let logURL,
           let log = try? Data(contentsOf: logURL) {
            let attachment = XCTAttachment(data: log, uniformTypeIdentifier: "public.plain-text")
            attachment.name = "render-log.jsonl"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
        if let logURL { try? FileManager.default.removeItem(at: logURL) }
    }

    // MARK: - Driving the app

    /// Launches on a freshly seeded library, the book left at `position`
    /// (`ink`, `highlight`, `link` or `plain`).
    func launch(position: String, fontSize: Int? = nil) {
        var arguments = ["--seed-reader-render", "--render-position=\(position)"]
        if let fontSize { arguments.append("--render-font-size=\(fontSize)") }
        launch(arguments: arguments)
    }

    /// Kills the app and starts it again on the same library.
    /// Kills the app and starts it again on the same library, at another font
    /// size when one is given (task 0127: a new layout for the saved position).
    /// With `restoringOpenBook`, the launch itself reopens the book that was
    /// open when the app died, as it does outside tests (task 0127).
    func relaunch(fontSize: Int? = nil, restoringOpenBook: Bool = false) {
        app.terminate()
        var arguments = ["--uitesting-no-seed"]
        if let fontSize { arguments.append("--render-font-size=\(fontSize)") }
        if restoringOpenBook { arguments.append("--restore-open-book") }
        launch(arguments: arguments)
    }

    private func launch(arguments: [String]) {
        app = XCUIApplication()
        app.launchArguments = ["--uitesting"] + arguments + extraLaunchArguments
        app.launchEnvironment["SHPINDLE_RENDER_LOG"] = logURL.path
        // The app's 10 s "uncover anyway" valve is for a chapter that never loads. On a
        // loaded host a slow restore would trip it and show the wrong page, so the
        // tests wait for the restore itself.
        app.launchEnvironment["SHPINDLE_REVEAL_FALLBACK_SECS"] = "\(renderRevealFallbackSeconds)"
        for (key, value) in launchEnvironment { app.launchEnvironment[key] = value }
        app.launch()
    }

    /// Opens the book from the library and returns every line of that session
    /// up to the moment it settled.
    @discardableResult
    func openBook(file: StaticString = #filePath, line: UInt = #line) -> [RenderEvent] {
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 30), "book card", file: file, line: line)
        let mark = events().count
        card.tap()
        return waitForSettled(after: mark, file: file, line: line)
    }

    func closeBook(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(showReaderHUD(in: app, at: blankOffset()), "HUD", file: file, line: line)
        let mark = events().count
        app.buttons[AccessibilityID.readerBackButton].tap()
        waitForEvents(after: mark, "reader closed", file: file, line: line) {
            $0.contains { $0.event == "close" }
        }
    }

    func turnForward(_ context: String = "") {
        turn(atX: 0.96, by: 1, context)
    }

    func turnBack(_ context: String = "") {
        turn(atX: 0.04, by: -1, context)
    }

    /// Taps a page edge and waits for the neighbouring page to be on screen.
    private func turn(atX x: Double, by step: Int, _ context: String) {
        guard let from = try? currentPage() else { return XCTFail("no page on screen") }
        let mark = events().count
        point(screen.width * x, screen.height / 2).tap()
        waitForEvents(after: mark, "a tap to turn the page \(context)", timeout: 30) {
            $0.compactMap(\.shownPage).last.map { $0.page == from.page + step } == true
        }
    }

    func point(_ x: Double, _ y: Double) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    /// The latest touch points the recorder found on the page.
    func touchPoints() -> RenderEvent? {
        events().last { $0.event == "decorations" }
    }

    /// A spot in the middle of the page with nothing of its own to tap.
    func blankPoint() -> XCUICoordinate {
        guard let blank = touchPoints()?.blank else {
            return app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        }
        return point(blank[0], blank[1])
    }

    func blankOffset() -> CGVector {
        guard let blank = touchPoints()?.blank else {
            return CGVector(dx: 0.5, dy: 0.5)
        }
        return CGVector(dx: blank[0] / screen.width, dy: blank[1] / screen.height)
    }

    /// Scrolls the Display sheet until the font size track can be touched.
    func scrollToFontSize() -> XCUIElement {
        let panel = app.otherElements[AccessibilityID.readerSettingsPanel]
        XCTAssertTrue(panel.waitForExistence(timeout: 20), "Display sheet")
        let slider = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Font size")).firstMatch
        for _ in 0..<10 where !(slider.exists && slider.isHittable) {
            // Hold before lifting, so the list does not fling past the row.
            panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).press(
                forDuration: 0.05,
                thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)),
                withVelocity: .slow, thenHoldForDuration: 0.2
            )
        }
        XCTAssertTrue(slider.waitForHittable(timeout: 10), "font size slider")
        return slider
    }

    // MARK: - Reading the log

    /// Task 0060: a paged page taller than its web view scrolls by the
    /// difference, which cancels vertical drags.
    func assertNoVerticalScroll(file: StaticString = #filePath, line: UInt = #line) {
        let overflow = events().last { $0.shownPage != nil }?.overflow
        XCTAssertNotNil(overflow, "no page on screen", file: file, line: line)
        XCTAssertLessThanOrEqual(
            overflow ?? 0, 0, "the page is taller than the web view", file: file, line: line
        )
    }

    func events() -> [RenderEvent] {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
        // A line still being written does not decode; it is read next time.
        return text.split(separator: "\n").compactMap {
            try? JSONDecoder().decode(RenderEvent.self, from: Data($0.utf8))
        }
    }

    @discardableResult
    func waitForEvents(
        after mark: Int,
        _ what: String,
        timeout: TimeInterval = 90,
        file: StaticString = #filePath,
        line: UInt = #line,
        until done: ([RenderEvent]) -> Bool
    ) -> [RenderEvent] {
        // A polled condition, not a sleep: `XCTNSPredicateExpectation` only
        // looks once a second, which alone would break the plan's time budget.
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let latest = Array(events().dropFirst(mark))
            if done(latest) { return latest }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        } while Date() < deadline
        let latest = Array(events().dropFirst(mark))
        XCTFail(
            "timed out waiting for \(what); last lines: \(latest.suffix(8))",
            file: file, line: line
        )
        return latest
    }

    /// Waits until the newest line after `mark` says the picture stopped changing.
    @discardableResult
    func waitForSettled(
        after mark: Int, file: StaticString = #filePath, line: UInt = #line
    ) -> [RenderEvent] {
        waitForEvents(after: mark, "the reader to settle", file: file, line: line) {
            $0.last?.event == "settled"
        }
    }

    /// The page on screen now.
    func currentPage(file: StaticString = #filePath, line: UInt = #line) throws -> RenderPage {
        try XCTUnwrap(
            events().reversed().lazy.compactMap(\.shownPage).first,
            "no page on screen", file: file, line: line
        )
    }
}
