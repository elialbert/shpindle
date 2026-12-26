// Task 0047: reopening an EPUB lands on the page it was left on. Runs a real
// Readium navigator and coordinator in a window of a chosen size.
// Task 0056: nothing else is passed on while the position is being restored.

#if canImport(UIKit)
import XCTest
import UIKit
import WebKit
@_spi(ShpindleTesting) import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

/// Shared fixtures and helpers. The tests are split into several classes so
/// parallel runs (scripts/run-tests.sh PARALLEL=1) can spread them over
/// simulator clones: XCTest hands out whole classes (task 0163).
@MainActor
class ReadiumEPUBReopenPageTestCase: XCTestCase {

    /// Window heights whose line-fit remainder changes the column count.
    /// Before the fix each of these reopened one page earlier, every time.
    fileprivate let driftingHeights: [CGFloat] = [688, 736]

    /// Remembered line fits, kept from other tests and the app.
    fileprivate let suiteName = "reopen-\(UUID().uuidString)"
    fileprivate lazy var defaults = UserDefaults(suiteName: suiteName)!

    override func tearDown() async throws {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    fileprivate func assertStaleLineFitIsCorrected(
        scriptHangs: ((String) -> Bool)?, scriptLimit: UInt64? = nil
    ) async throws {
        let publication = try await openFixture()
        let size = CGSize(width: 402, height: driftingHeights[0])
        let saved = locator(publication.readingOrder[0], progression: 0)
        let key = ReadiumReaderCoordinator.lineFitKey("task0047")
        let first = try await Reader(
            defaults: defaults, publication: publication, size: size, initialLocation: nil)
        let expected = try await first.settledPage()
        let fit = defaults.double(forKey: key)
        first.close()
        forgetLineFits()
        defaults.set(fit + 23, forKey: key)

        let start = ReaderOpenTrace.marks.count
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: size, initialLocation: saved,
            settle: false, scriptHangs: scriptHangs, scriptLimit: scriptLimit)
        defer { reader.close() }
        let page = try await reader.settledPage()
        XCTAssertEqual(reader.seededFit, fit + 23, accuracy: 0.001)
        XCTAssertEqual(page.height, expected.height)
        XCTAssertEqual(reader.frames.compactMap(\.shown).removingRepeats(), [
            Frame.Page(index: expected.index, count: expected.count)
        ])
        XCTAssertEqual(defaults.double(forKey: key), fit, accuracy: 0.001)
        // Task 0173: corrected under the cover, without the fallback.
        let marks = ReaderOpenTrace.marks.dropFirst(start).map(\.name)
        XCTAssertFalse(marks.contains("restoreFallback"), "open marks: \(marks)")
    }

    /// Reads on 40 pages and closes, returning where that was.
    fileprivate func leave(
        _ publication: Publication, size: CGSize
    ) async throws -> (Frame.Page, ReadiumShared.Locator) {
        let first = try await Reader(
            defaults: defaults, publication: publication, size: size, initialLocation: nil)
        await first.turnForward(40)
        let left = try await first.settledPage()
        let saved = try XCTUnwrap(first.locators.last)
        first.close()
        return (Frame.Page(index: left.index, count: left.count), saved)
    }

    fileprivate func forgetLineFits() {
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix(ReadiumReaderCoordinator.lineFitKey(nil)) {
            defaults.removeObject(forKey: key)
        }
    }

    fileprivate func locator(_ link: ReadiumShared.Link, progression: Double) -> ReadiumShared.Locator {
        ReadiumShared.Locator(
            href: link.url(), mediaType: .xhtml, locations: .init(progression: progression))
    }

    /// Two reflowable chapters; the second's paragraphs have a taller line,
    /// so its pitch and fit differ. Inline and important: ReadiumCSS's user
    /// settings outrank the book's own style sheets.
    fileprivate func twoChapterBook() throws -> URL {
        let text = String(repeating: "The quick brown fox jumps over the lazy dog again and again. ", count: 12)
        func chapter(_ title: String, paragraphStyle: String) -> Data {
            let body = (1...30).map { "<p style=\"\(paragraphStyle)\">\($0). \(text)</p>" }.joined()
            return Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml">
              <head><title>\(title)</title></head>
              <body><h1>\(title)</h1>\(body)</body>
            </html>
            """.utf8)
        }
        let entries: [ZIPWriter.Entry] = [
            .init(name: "mimetype", data: Data("application/epub+zip".utf8)),
            .init(name: "META-INF/container.xml", data: Data("""
            <?xml version="1.0"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """.utf8)),
            .init(name: "content.opf", data: Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="id">task0149-chapters</dc:identifier>
                <dc:title>Chapters</dc:title><dc:language>en</dc:language>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
                <item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine><itemref idref="c1"/><itemref idref="c2"/></spine>
            </package>
            """.utf8)),
            .init(name: "nav.xhtml", data: Data("""
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
              <head><title>Nav</title></head>
              <body><nav epub:type="toc"><ol><li><a href="c1.xhtml">One</a></li>
              <li><a href="c2.xhtml">Two</a></li></ol></nav></body>
            </html>
            """.utf8)),
            .init(name: "c1.xhtml", data: chapter("One", paragraphStyle: "")),
            .init(name: "c2.xhtml", data: chapter("Two", paragraphStyle: "line-height: 2.3 !important")),
        ]
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("task0149-\(UUID().uuidString).epub")
        try ZIPWriter.createArchive(entries: entries).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    fileprivate func fixedLayoutBook(pages: Int) throws -> URL {
        let ids = (1...pages).map { "p\($0)" }
        var entries: [ZIPWriter.Entry] = [
            .init(name: "mimetype", data: Data("application/epub+zip".utf8)),
            .init(name: "META-INF/container.xml", data: Data("""
            <?xml version="1.0"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """.utf8)),
            .init(name: "content.opf", data: Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="id">task0056-fixed</dc:identifier>
                <dc:title>Fixed</dc:title><dc:language>en</dc:language>
                <meta property="rendition:layout">pre-paginated</meta>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                \(ids.map { "<item id=\"\($0)\" href=\"\($0).xhtml\" media-type=\"application/xhtml+xml\"/>" }.joined())
              </manifest>
              <spine>\(ids.map { "<itemref idref=\"\($0)\"/>" }.joined())</spine>
            </package>
            """.utf8)),
            .init(name: "nav.xhtml", data: Data("""
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
              <head><title>Nav</title></head>
              <body><nav epub:type="toc"><ol><li><a href="p1.xhtml">Start</a></li></ol></nav></body>
            </html>
            """.utf8)),
        ]
        entries += ids.map { id in
            .init(name: "\(id).xhtml", data: Data("""
            <html xmlns="http://www.w3.org/1999/xhtml">
              <head><title>\(id)</title><meta name="viewport" content="width=600, height=800"/></head>
              <body><p>Page \(id)</p></body>
            </html>
            """.utf8))
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("task0056-\(UUID().uuidString).epub")
        try ZIPWriter.createArchive(entries: entries).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// An ink layer holding one stroke anchored at `locator`.
    fileprivate func inkLayer(
        on locator: ReadiumShared.Locator, publication: Publication
    ) async throws -> InkPageLayerModel {
        let session = InkDrawingSession()
        _ = try await session.commitStroke(
            InkStroke(points: [InkPoint(x: 100, y: 100), InkPoint(x: 800, y: 100)]),
            pageAnchor: InkAnchorBuilder.makeAnchor(from: locator),
            layout: InkLayout(aspectRatio: 0.6, fontSize: 20, layoutId: InkConstants.readiumLayoutId),
            bookId: "task0050", bookFingerprintKey: "task0050", fileSha256: nil)
        let model = InkPageLayerModel()
        model.session = session
        model.readingOrderHrefs = publication.readingOrder.map { InkAnchorBuilder.normalizeHref($0.href) }
        model.contentBox = CGRect(x: 20, y: 20, width: 360, height: 600)
        return model
    }

    fileprivate func openFixture() async throws -> Publication {
        let url = try XCTUnwrap(Bundle.main.url(
            forResource: "long-chapter", withExtension: "epub", subdirectory: "DebugFixtures"))
        return try await open(url)
    }

    fileprivate func open(_ url: URL) async throws -> Publication {
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case let .ready(publication) = viewModel.state else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return publication
    }
}

/// Reopening lands on the saved page, and a turn moves on from it.
@MainActor
final class ReadiumEPUBReopenPageTests: ReadiumEPUBReopenPageTestCase {

    func testReopeningRepeatedlyLandsOnTheSamePage() async throws {
        let publication = try await openFixture()
        for height in driftingHeights {
            let size = CGSize(width: 402, height: height)
            let first = try await Reader(defaults: defaults, publication: publication, size: size, initialLocation: nil)
            await first.turnForward(40)
            let left = try await first.settledPage()
            var saved = try XCTUnwrap(first.locators.last)
            first.close()

            for reopen in 1...3 {
                let reader = try await Reader(defaults: defaults, publication: publication, size: size, initialLocation: saved)
                let page = try await reader.settledPage()
                XCTAssertEqual(page.index, left.index, "height \(height), reopen \(reopen)")
                // Nothing the host would save may point anywhere else.
                XCTAssertEqual(
                    Set(reader.locators.compactMap(\.locations.progression)),
                    Set([saved.locations.progression].compactMap { $0 }),
                    "height \(height), reopen \(reopen)")
                saved = try XCTUnwrap(reader.locators.last)
                reader.close()
            }
        }
    }

    func testPageTurnAfterReopeningMovesOnFromTheSavedPage() async throws {
        let publication = try await openFixture()
        let size = CGSize(width: 402, height: driftingHeights[0])
        let first = try await Reader(defaults: defaults, publication: publication, size: size, initialLocation: nil)
        await first.turnForward(40)
        let left = try await first.settledPage()
        let saved = try XCTUnwrap(first.locators.last)
        first.close()

        let reader = try await Reader(defaults: defaults, publication: publication, size: size, initialLocation: saved)
        _ = try await reader.settledPage()
        await reader.turnForward(1)
        let page = try await reader.settledPage()
        XCTAssertEqual(page.index, left.index + 1)
        reader.close()
    }

    /// Task 0252: after a burst of turns the web view's scroll can jump back to
    /// an older page for a moment. Here it does so between a location's
    /// progression and its anchor, and is over by the next read: the location
    /// carries the anchor of the page shown.
    func testAScrollJumpBackDuringTheAnchorReadStillSavesThePageShown() async throws {
        try await assertAJumpBackSavesThePageShown(jumpedReads: 1, savesAnchor: true)
    }

    /// Task 0252: the jump-back outlasts every retry. The location is saved
    /// without an anchor rather than with the other page's.
    func testAScrollJumpBackThatOutlastsTheRetriesNeverSavesTheOtherPage() async throws {
        try await assertAJumpBackSavesThePageShown(jumpedReads: .max, savesAnchor: false)
    }

    private func assertAJumpBackSavesThePageShown(jumpedReads: Int, savesAnchor: Bool) async throws {
        let publication = try await openFixture()
        let size = CGSize(width: 402, height: driftingHeights[0])
        var lines: [String] = []
        PositionTrace.sink = { if $0.hasPrefix("anchor-mismatch") { lines.append($0) } }
        defer { PositionTrace.sink = nil }

        let first = try await Reader(defaults: defaults, publication: publication, size: size, initialLocation: nil)
        await first.turnForward(40)
        // WebKit's own jump-backs after the burst are over before one is forced
        // (they can undo turns, so the page is not always 40).
        _ = try await first.settledPage()
        let mark = first.locators.count
        lines = []
        first.jumpBack(toPage: 1, duringReads: jumpedReads)
        await first.turnForward(1)
        let left = try await first.settledPage()
        XCTAssertGreaterThan(first.jumpBacks, 0, "no jump-back was forced; the test shows nothing")
        XCTAssertGreaterThan(left.index, 1)
        XCTAssertEqual(left.index, first.jumpedFrom)
        let saved = try XCTUnwrap(first.locators.last)
        XCTAssertEqual(
            try XCTUnwrap(saved.locations.progression), Double(left.index) / Double(left.count), accuracy: 0.002)
        for delivered in first.locators.dropFirst(mark) {
            guard let anchor = ContentAnchor(locator: delivered) else { continue }
            let page = try await first.page(of: anchor)
            XCTAssertEqual(page, left.index, "delivered anchor \(anchor.offset) of another page")
        }
        if savesAnchor { XCTAssertNotNil(ContentAnchor(locator: saved), "the anchor was not read again") }
        XCTAssertTrue(lines.contains("anchor-mismatch anchorPage=2 page=\(left.index + 1)"), "traced: \(lines)")
        first.close()

        let reader = try await Reader(defaults: defaults, publication: publication, size: size, initialLocation: saved)
        let page = try await reader.settledPage()
        reader.close()
        XCTAssertEqual(page.index, left.index, "reopened on another page")
    }

    /// Task 0056: the page probe returns nothing for fixed layout.
    func testFixedLayoutBookFinishesItsRestore() async throws {
        let publication = try await open(try fixedLayoutBook(pages: 4))
        XCTAssertEqual(publication.metadata.layout, .fixed)
        let saved = locator(publication.readingOrder[2], progression: 0)

        let reader = try await Reader(
            defaults: defaults, publication: publication, size: CGSize(width: 402, height: 688),
            initialLocation: saved, settle: false)
        // A restore that gives up passes nothing on, so this tells them apart.
        try await reader.waitUntil("the restore to finish") {
            !reader.locators.isEmpty && !reader.isCovered
        }
        XCTAssertEqual(reader.locators.first?.href.string, saved.href.string)
        reader.close()
    }

    /// PR #257 review: a zoomed fixed-layout page keeps its up/down panning; at its fit scale
    /// the reader holds such drags (task 0249).
    func testZoomedFixedLayoutPageKeepsItsVerticalPan() async throws {
        let publication = try await open(try fixedLayoutBook(pages: 4))
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: CGSize(width: 402, height: 688),
            initialLocation: locator(publication.readingOrder[2], progression: 0), settle: false)
        defer { reader.close() }
        try await reader.waitUntil("the restore to finish") {
            !reader.locators.isEmpty && !reader.isCovered
        }
        let pan = VelocityPan()
        reader.coordinator.pageTurnPan = pan
        func claims(_ velocity: CGPoint) -> Bool {
            pan.fixedVelocity = velocity
            return reader.coordinator.gestureRecognizerShouldBegin(pan)
        }
        let up = CGPoint(x: -100, y: -900), sideways = CGPoint(x: -900, y: -100)
        let scrollView = try XCTUnwrap(
            ReadiumReaderCoordinator.pageWebView(in: reader.navigator.view)).scrollView

        XCTAssertTrue(claims(up), "at its fit scale")

        scrollView.setZoomScale(scrollView.minimumZoomScale * 2, animated: false)
        XCTAssertGreaterThan(scrollView.zoomScale, scrollView.minimumZoomScale * 1.5, "zoomed in")
        XCTAssertFalse(claims(up), "zoomed in, the page pans")
        XCTAssertTrue(claims(sideways), "zoomed in, a sideways swipe still turns the page")
    }

    func testClosingBeforeTheRestoreEndsPassesNothingOn() async throws {
        let publication = try await openFixture()
        let saved = locator(publication.readingOrder[0], progression: 0.5)
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: CGSize(width: 402, height: 688),
            initialLocation: saved, settle: false)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(reader.isCovered)
        reader.close()
        XCTAssertEqual(reader.locators.count, 0)
    }
}

/// A pan that reports a set velocity.
private final class VelocityPan: UIPanGestureRecognizer {
    var fixedVelocity = CGPoint.zero
    override func velocity(in view: UIView?) -> CGPoint { fixedVelocity }
}

/// Only the saved page shows while a remembered line fit is checked or corrected.
@MainActor
final class ReadiumEPUBReopenStaleFitTests: ReadiumEPUBReopenPageTestCase {

    /// Task 0050: the reopened book never shows another page on the way, and
    /// ink is only ever drawn on the page it belongs to.
    func testReopeningShowsOnlyTheSavedPageAndItsInk() async throws {
        let publication = try await openFixture()
        for height in driftingHeights {
            let size = CGSize(width: 402, height: height)
            let first = try await Reader(defaults: defaults, publication: publication, size: size, initialLocation: nil)
            await first.turnForward(40)
            let left = try await first.settledPage()
            let saved = try XCTUnwrap(first.locators.last)
            first.close()
            let ink = try await inkLayer(on: saved, publication: publication)

            let reader = try await Reader(
                defaults: defaults, publication: publication, size: size, initialLocation: saved, ink: ink)
            _ = try await reader.settledPage()
            let frames = reader.frames
            reader.close()

            let target = Frame.Page(index: left.index, count: left.count)
            XCTAssertEqual(
                frames.compactMap(\.shown).removingRepeats(), [target],
                "height \(height): pages put on screen")
            XCTAssertEqual(
                frames.filter(\.hasInk).compactMap(\.loaded).removingRepeats(), [target],
                "height \(height): pages ink was drawn on")
            XCTAssertEqual(
                frames.filter { $0.shown != nil }.map(\.hasInk).removingRepeats().last, true,
                "height \(height): the saved page ends with its ink")
            XCTAssertLessThanOrEqual(
                frames.map(\.hasInk).removingRepeats().filter { $0 }.count, 1,
                "height \(height): ink was drawn, cleared and drawn again")
        }
    }

    func testWrongRememberedLineFitStillShowsOnlyTheSavedPage() async throws {
        let publication = try await openFixture()
        let size = CGSize(width: 402, height: driftingHeights[0])
        let (left, saved) = try await leave(publication, size: size)
        // Every remembered fit for this book, keyed or not, is made wrong.
        let wrongKeys = defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(ReadiumReaderCoordinator.lineFitKey(nil)) && $0 != "readerLineFitIndex" }
        let key = ReadiumReaderCoordinator.lineFitKey("task0047")
        let right = defaults.double(forKey: key)
        XCTAssertGreaterThan(right, 0)
        let signature = ReaderLineFitMemory.signature(of: ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .paper, typography: TypographySettings(), calibratedFontSizePt: 20))
        let keyed = ReaderLineFitMemory.key(book: "task0047", signature: signature)
        XCTAssertTrue(wrongKeys.contains(keyed))
        for wrong in wrongKeys { defaults.set(right + 23, forKey: wrong) }

        let reader = try await Reader(
            defaults: defaults, publication: publication, size: size, initialLocation: saved)
        XCTAssertEqual(reader.seededFit, right + 23, accuracy: 0.001)
        XCTAssertEqual(reader.frames.compactMap(\.shown).removingRepeats(), [left])
        XCTAssertEqual(
            Set(reader.locators.compactMap(\.locations.progression)),
            Set([saved.locations.progression].compactMap { $0 }))
        XCTAssertEqual(defaults.double(forKey: keyed), right, accuracy: 0.001)
        XCTAssertEqual(defaults.double(forKey: key), right, accuracy: 0.001)
        reader.close()
    }

    func testStaleLineFitOnFirstPageIsCorrectedWithoutSlowRestore() async throws {
        try await assertStaleLineFitIsCorrected(scriptHangs: nil)
    }

    func testStaleLineFitOnFirstPageIsCorrectedWithPullProbes() async throws {
        // Supplying the script hook disables the debug bridge, as in a release build.
        try await assertStaleLineFitIsCorrected(scriptHangs: { _ in false })
    }

    /// Task 0139: the open's first line-fit pull can go unanswered, when the
    /// page is busy laying out the chapter or Readium replaces its view. The
    /// stale fit must still be corrected while the page is covered, not by the
    /// slow restore, which can show the stale layout first.
    func testStaleLineFitIsCorrectedWhenTheFirstPullGoesUnanswered() async throws {
        var lineFitPulls = 0
        try await assertStaleLineFitIsCorrected(scriptHangs: { script in
            guard script.contains("cs.lineHeight") else { return false }
            lineFitPulls += 1
            return lineFitPulls == 1
        }, scriptLimit: 300_000_000)
    }
}

/// The cover over a slow or unanswered restore lifts, and shows only the saved page.
@MainActor
final class ReadiumEPUBReopenCoverTests: ReadiumEPUBReopenPageTestCase {

    /// Task 0058: as when Readium replaces the page view a script waits on.
    /// Task 0173: the line-fit pulls are the only page scripts left in a
    /// restore; with none answered it still ends on the saved page.
    func testPageIsUncoveredOnTheSavedPageWhenNoScriptReturns() async throws {
        let publication = try await openFixture()
        let size = CGSize(width: 402, height: driftingHeights[0])
        let (left, saved) = try await leave(publication, size: size)

        let reader = try await Reader(
            defaults: defaults, publication: publication, size: size,
            initialLocation: saved, settle: false, scriptHangs: { _ in true }, scriptLimit: 300_000_000)
        try await reader.waitUntil("the page to be uncovered") { !reader.isCovered }
        let page = try await reader.settledPage()
        XCTAssertEqual(page.index, left.index)
        XCTAssertEqual(reader.frames.compactMap(\.shown).removingRepeats(), [left])
        XCTAssertEqual(reader.locators.first?.locations.progression, saved.locations.progression)
        // And a turn is not blocked.
        await reader.swipeForward()
        let turned = try await reader.settledPage()
        XCTAssertEqual(turned.index, left.index + 1)
        reader.close()
    }

    /// Task 0050: a restore that never ends (here, a line fit held forever)
    /// is uncovered by the fallback, and passes nothing on.
    func testFallbackUncoversARestoreThatNeverEnds() async throws {
        let publication = try await openFixture()
        let size = CGSize(width: 402, height: driftingHeights[0])
        let (_, saved) = try await leave(publication, size: size)
        forgetLineFits()

        let gate = ScriptGate()
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: size,
            initialLocation: saved, settle: false, revealFallbackDelay: 4_000_000_000)
        reader.holdLineFits { await gate.wait() }
        try await reader.waitUntil("the line fit to be held") { gate.waiting > 0 }
        XCTAssertTrue(reader.isCovered)
        try await reader.waitUntil("the fallback to uncover the page") { !reader.isCovered }
        XCTAssertEqual(reader.locators.count, 0)
        gate.open()
        reader.close()
    }
}

/// Font size and typography changes keep the place and refit the line.
@MainActor
final class ReadiumEPUBReopenTypographyTests: ReadiumEPUBReopenPageTestCase {

    /// Task 0081: a font size change must not leave the next open a stale fit.
    func testReopenAfterFontSizeChangeSeedsThatSizesFit() async throws {
        let publication = try await openFixture()
        let size = CGSize(width: 402, height: driftingHeights[0])
        var saved: [CGFloat: (Frame.Page, ReadiumShared.Locator, Double)] = [:]
        for fontSize: CGFloat in [18, 26] {
            let first = try await Reader(
                defaults: defaults, publication: publication, size: size,
                initialLocation: nil, fontSize: fontSize)
            await first.turnForward(20)
            let left = try await first.settledPage()
            let locator = try XCTUnwrap(first.locators.last)
            let fit = defaults.double(forKey: ReadiumReaderCoordinator.lineFitKey("task0047"))
            first.close()
            saved[fontSize] = (Frame.Page(index: left.index, count: left.count), locator, fit)
        }
        // Back and forth: each open is seeded with the fit of its own size.
        for fontSize: CGFloat in [18, 26, 18] {
            let (left, locator, fit) = try XCTUnwrap(saved[fontSize])
            let reader = try await Reader(
                defaults: defaults, publication: publication, size: size,
                initialLocation: locator, fontSize: fontSize)
            XCTAssertEqual(reader.seededFit, fit, accuracy: 0.001, "font \(fontSize)")
            XCTAssertEqual(reader.frames.compactMap(\.shown).removingRepeats(), [left], "font \(fontSize)")
            reader.close()
        }
    }

    /// Task 0083: Readium applies a font size as CSS only, which keeps the
    /// column the web view was on: the same page number, an earlier place in
    /// the text. The reader must stay at the place it was reading.
    func testFontSizeChangeKeepsThePlaceNotThePageNumber() async throws {
        let publication = try await openFixture()
        let size = CGSize(width: 402, height: driftingHeights[0])
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: size,
            initialLocation: nil)
        defer { reader.close() }
        // Turns are ignored while the open restore covers the page.
        try await reader.waitUntil("the page to be uncovered") { !reader.isCovered }
        await reader.turnForward(20)
        let before = try await reader.settledPage()
        XCTAssertGreaterThan(before.index, 10)
        try await reader.waitUntil("the settled page to be reported") {
            guard let progression = reader.locators.last?.locations.progression else { return false }
            return Int(progression * Double(before.count) + 0.002) == before.index
        }
        let place = try XCTUnwrap(reader.locators.last?.locations.progression)

        // The reader opens at a calibrated 20 pt.
        for fontSize: CGFloat in [28, 20] {
            let mark = reader.locators.count
            let frameMark = reader.frames.count
            reader.changeFontSize(fontSize)
            // The restore must finish, uncover the page and deliver a location.
            try await reader.waitUntil("font \(fontSize) restore to finish") {
                reader.restoreFinished && !reader.isCovered && reader.locators.count > mark
            }
            // The recorder runs on the display link: wait for a frame recorded
            // after the uncover, and require it to show the page.
            let uncovered = reader.frames.count
            try await reader.waitUntil("font \(fontSize) page to be shown") {
                reader.frames.count > uncovered && reader.frames.last?.shown != nil
            }
            let after = try await reader.settledPage()
            let expected = Int(place * Double(after.count) + 0.002)
            XCTAssertLessThanOrEqual(
                abs(after.index - expected), 1,
                "font \(fontSize): page \(after.index + 1)/\(after.count), place \(place)")
            if fontSize == 20 { XCTAssertEqual(after.count, before.count) } else {
                XCTAssertGreaterThan(after.count, before.count, "font \(fontSize) never applied")
            }
            // Nothing earlier in the text may be saved on the way.
            for saved in reader.locators.dropFirst(mark) {
                let progression = try XCTUnwrap(saved.locations.progression)
                XCTAssertGreaterThanOrEqual(
                    progression, place - 1.5 / Double(after.count), "font \(fontSize): saved \(progression)")
            }
            // Every page put on screen meanwhile is at the place.
            for shown in reader.frames.dropFirst(frameMark).compactMap(\.shown) where shown.count == after.count {
                XCTAssertLessThanOrEqual(
                    abs(shown.index - expected), 1, "font \(fontSize): showed \(shown.index + 1)/\(shown.count)")
            }
            // Saving resumes: a page turn after the change is delivered.
            let turnMark = reader.locators.count
            await reader.turnForward(1)
            try await reader.waitUntil("font \(fontSize) page turn to be saved") {
                reader.locators.count > turnMark
            }
            let turned = try XCTUnwrap(reader.locators.last?.locations.progression)
            // Against the page turned from: it may start a page before `place` (allowed above).
            let turnedFrom = Double(after.index) / Double(after.count)
            XCTAssertGreaterThan(turned, turnedFrom + 0.5 / Double(after.count), "font \(fontSize): the turn was not saved")
        }
    }

    /// Task 0149: a settings fit takes a font-size change from the bridge,
    /// and pulls after the short settings wait when the bridge sees no layout
    /// change, instead of sitting out the old 2 s. The elapsed times are only
    /// recorded (activities `LINEFIT-TIMING`) for the task report.
    func testSettingsLineFitTakesTheBridgeOrTheShortPull() async throws {
        let publication = try await openFixture()
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: CGSize(width: 402, height: driftingHeights[0]),
            initialLocation: nil)
        defer { reader.close() }
        try await reader.waitUntil("the page to be uncovered") { !reader.isCovered }
        await reader.turnForward(5)
        _ = try await reader.settledPage()
        // The last pass changes a layout preference to the value Readium
        // already uses: no CSS changes, the bridge sees nothing, and the fit
        // pulls after the short settings wait.
        for fontSize: CGFloat? in [24, 20, 28, 20, nil] {
            if fontSize == nil {
                // Late reflow events of the previous font change would show up
                // as a layout change after the baseline and make the bridge
                // "see" this no-CSS change (0186).
                await reader.lineFitSettled()
                try await reader.bridgeQuiet()
            }
            let runs = reader.lineFitRuns.count
            let trace = fontSize.map { reader.changeFontSize($0) } ?? reader.changeIgnoredLayoutPreference()
            let cssChanges = fontSize != nil
            let fontSize = fontSize ?? 0
            try await reader.waitUntil("font \(fontSize) line fit") {
                trace.offset(for: "lineFitMeasured") != nil
            }
            try await reader.waitUntil("font \(fontSize) restore to finish") {
                reader.restoreFinished && !reader.isCovered
            }
            let start = try XCTUnwrap(trace.offset(for: "lineFitStart"))
            let measured = try XCTUnwrap(trace.offset(for: "lineFitMeasured"))
            let applied = trace.offset(for: "lineFitApplied").map { String(format: "%.0f", $0 - start) } ?? "-"
            let push = trace.offset(for: "lineFitPush") != nil
            XCTContext.runActivity(named: String(
                format: "LINEFIT-TIMING font=%.0f bridge=%@ startToMeasured=%.0fms startToApplied=%@ms",
                fontSize, push ? "push" : "pull", measured - start, applied)) { _ in }
            let run = try XCTUnwrap(
                reader.lineFitRuns.dropFirst(runs).last { $0.afterPreferences }, "font \(fontSize): no settings fit")
            XCTAssertTrue(run.measured, "font \(fontSize)")
            XCTAssertEqual(run.waits.first, LineFitBridgeWait.preferencesFirst, "font \(fontSize)")
            if cssChanges {
                XCTAssertTrue(run.usedBridge, "font \(fontSize): the bridge never saw the change")
            } else {
                // Nothing seen by the first wait: pull now, no second wait.
                XCTAssertEqual(run.waits, [LineFitBridgeWait.preferencesFirst])
                XCTAssertFalse(run.usedBridge)
            }
        }
    }

    /// Task 0149: a pull at 0.6 s can run before Readium applies the new
    /// CSS. Here the CSS lands after the pull (a page script stands in for a
    /// late Readium commit); the bridge reports it and the fit follows.
    func testTypographyLandingAfterAnEarlySettingsPullIsRefitted() async throws {
        let publication = try await openFixture()
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: CGSize(width: 402, height: driftingHeights[0]),
            initialLocation: nil)
        defer { reader.close() }
        try await reader.waitUntil("the page to be uncovered") { !reader.isCovered }
        _ = try await reader.settledPage()
        let before = reader.lineFitExtra
        reader.setLateWatchWindow(.seconds(60))

        let runs = reader.lineFitRuns.count
        reader.startSettingsRefit()
        try await reader.waitUntil("the settings fit to pull") { !reader.isLineFitDelayed }
        let run = try XCTUnwrap(reader.lineFitRuns.dropFirst(runs).last { $0.afterPreferences })
        XCTAssertEqual(run.waits, [LineFitBridgeWait.preferencesFirst])
        XCTAssertFalse(run.usedBridge)
        XCTAssertEqual(reader.lineFitExtra, before, accuracy: 0.001)
        // A page turn in the same chapter before the CSS lands: its location
        // refit reads the bridge's old sample and must not end the watch.
        let reports = reader.locators.count
        await reader.turnForward(1)
        try await reader.waitUntil("the turn to be reported") { reader.locators.count > reports }
        await reader.lineFitSettled()
        XCTAssertEqual(reader.lineFitExtra, before, accuracy: 0.001)

        // An orientation notification without a width change: a generic
        // delayed refit in the same chapter accepts the old sample and must
        // leave the watch alive.
        reader.startGenericDelayedRefit()
        try await reader.waitUntil("the generic refit to end") { !reader.isLineFitDelayed }
        await reader.lineFitSettled()
        XCTAssertEqual(reader.lineFitExtra, before, accuracy: 0.001)

        try await reader.applyLateTypography()
        try await reader.waitUntil("the late typography to be refitted") { reader.lateTypographyRefits == 1 }
        await reader.lineFitSettled()
        let fresh = try await reader.measuredFit()
        XCTAssertGreaterThan(abs(fresh - before), 0.001, "the late CSS did not change the fit")
        XCTAssertEqual(reader.lineFitExtra, fresh, accuracy: 0.001, "the fit stayed on the old typography")
    }

    /// Task 0156: the CSS lands while a generic delayed refit is still
    /// running (held after its bridge sample, which is the old typography).
    /// The watch's refit must wait for it and then fit the new typography.
    func testLateTypographyDuringARunningGenericRefitIsRefitted() async throws {
        let publication = try await openFixture()
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: CGSize(width: 402, height: driftingHeights[0]),
            initialLocation: nil)
        defer { reader.close() }
        try await reader.waitUntil("the page to be uncovered") { !reader.isCovered }
        _ = try await reader.settledPage()
        let before = reader.lineFitExtra
        reader.setLateWatchWindow(.seconds(60))

        reader.startSettingsRefit()
        try await reader.waitUntil("the settings fit to pull") { !reader.isLineFitDelayed }
        let gate = ScriptGate()
        reader.holdLineFits { await gate.wait() }
        let runsBeforeGeneric = reader.lineFitRuns.count
        reader.startGenericDelayedRefit()
        try await reader.waitUntil("the generic refit to be held") { gate.waiting > 0 }
        XCTAssertTrue(reader.isLineFitDelayed)

        try await reader.applyLateTypography()
        try await reader.waitUntil("the watch to see the CSS") { reader.lateTypographyRefits == 1 }
        // The watch is now waiting for the held run; join its refit below.
        let watch = try XCTUnwrap(reader.lateWatchTask)
        gate.open()
        await watch.value
        await reader.lineFitSettled()
        try await reader.waitUntil("the generic refit to end") { !reader.isLineFitDelayed }
        await reader.lineFitSettled()
        // The held generic run records first (the watch's refit joins after it), so
        // take the first record past the ones before it started, not the last
        // non-settings one, which is the watch-triggered refit (0167).
        let generic = try XCTUnwrap(reader.lineFitRuns.dropFirst(runsBeforeGeneric).first)
        XCTAssertFalse(generic.afterPreferences, "the first run after the generic refit started is not the generic run")
        XCTAssertTrue(generic.usedBridge, "the generic refit pulled the new CSS instead of taking the old sample")
        let fresh = try await reader.measuredFit()
        XCTAssertGreaterThan(abs(fresh - before), 0.001, "the late CSS did not change the fit")
        XCTAssertEqual(reader.lineFitExtra, fresh, accuracy: 0.001, "the held refit dropped the watch's")
    }
}

/// Rotation, width changes and chapter turns during a refit.
@MainActor
final class ReadiumEPUBReopenResizeTests: ReadiumEPUBReopenPageTestCase {

    /// Task 0156: a rotation inside the settings window inherits the pending
    /// check, with its own fit as the baseline; CSS landing after it is fitted.
    func testRotationInheritsThePendingTypographyCheck() async throws {
        let publication = try await openFixture()
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: CGSize(width: 402, height: 688),
            initialLocation: nil)
        defer { reader.close() }
        try await reader.waitUntil("the page to be uncovered") { !reader.isCovered }
        _ = try await reader.settledPage()
        reader.setLateWatchWindow(.seconds(60))

        reader.startSettingsRefit()
        try await reader.waitUntil("the settings fit to pull") { !reader.isLineFitDelayed }
        reader.resize(to: CGSize(width: 688, height: 402))
        _ = try await reader.settledPage()
        await reader.lineFitSettled()
        try await reader.waitUntil("the rotation fit to end") { !reader.isLineFitDelayed }
        XCTAssertEqual(reader.lateTypographyRefits, 0, "the width change alone used the watch up")
        let rotated = reader.lineFitExtra

        try await reader.applyLateTypography()
        try await reader.waitUntil("the late typography to be refitted") { reader.lateTypographyRefits == 1 }
        await reader.lineFitSettled()
        let fresh = try await reader.measuredFit()
        XCTAssertGreaterThan(abs(fresh - rotated), 0.001, "the late CSS did not change the fit")
        XCTAssertEqual(reader.lineFitExtra, fresh, accuracy: 0.001, "the rotation dropped the typography check")
    }

    /// Task 0156: a second width change before the first rotation's fit has
    /// re-armed the check must still hand the check on.
    func testTwoWidthChangesKeepThePendingTypographyCheck() async throws {
        let publication = try await openFixture()
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: CGSize(width: 402, height: 688),
            initialLocation: nil)
        defer { reader.close() }
        try await reader.waitUntil("the page to be uncovered") { !reader.isCovered }
        _ = try await reader.settledPage()
        reader.setLateWatchWindow(.seconds(60))

        reader.startSettingsRefit()
        try await reader.waitUntil("the settings fit to pull") { !reader.isLineFitDelayed }
        let gate = ScriptGate()
        reader.holdLineFits { await gate.wait() }
        reader.resize(to: CGSize(width: 688, height: 402))
        try await reader.waitUntil("the first rotation fit to be held") { gate.waiting >= 1 }
        reader.resize(to: CGSize(width: 600, height: 402))
        try await reader.waitUntil("the second rotation fit to be held") { gate.waiting >= 2 }
        gate.open()
        _ = try await reader.settledPage()
        await reader.lineFitSettled()
        try await reader.waitUntil("the rotation fit to end") { !reader.isLineFitDelayed }
        let rotated = reader.lineFitExtra

        try await reader.applyLateTypography()
        try await reader.waitUntil("the late typography to be refitted") { reader.lateTypographyRefits == 1 }
        await reader.lineFitSettled()
        let fresh = try await reader.measuredFit()
        XCTAssertGreaterThan(abs(fresh - rotated), 0.001, "the late CSS did not change the fit")
        XCTAssertEqual(reader.lineFitExtra, fresh, accuracy: 0.001, "the second rotation lost the typography check")
    }

    /// Task 0149: a location in another chapter while a delayed refit waits
    /// used to be dropped, leaving the old chapter's fit. Chapter two has a
    /// larger line pitch. The delayed refit's pull is held at the script gate
    /// while Readium turns to chapter two and reports it, then released.
    func testChapterTurnDuringADelayedRefitFitsTheNewChapter() async throws {
        let publication = try await open(twoChapterBook())
        let gate = ScriptGate(open: true)
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: CGSize(width: 402, height: driftingHeights[0]),
            initialLocation: nil, scriptLimit: 600_000_000_000, scriptGate: { await gate.wait() })
        defer { reader.close() }
        try await reader.waitUntil("the page to be uncovered") { !reader.isCovered }
        _ = try await reader.settledPage()
        await reader.lineFitSettled()
        let chapterOne = reader.lineFitExtra
        let measuredOne = try await reader.measuredFit()
        XCTAssertEqual(measuredOne, chapterOne, accuracy: 0.001)

        gate.close()
        reader.startSettingsRefit()
        try await reader.waitUntil("the delayed refit's pull to start") { gate.waiting > 0 }
        XCTAssertTrue(reader.isLineFitDelayed)
        await reader.go(to: publication.readingOrder[1])
        try await reader.waitUntil("chapter two to be reported") {
            reader.currentChapter == InkAnchorBuilder.normalizeHref(publication.readingOrder[1].href)
        }
        XCTAssertTrue(reader.isRefitHeld, "the turn's refit ran under the delayed one")
        gate.open()
        try await reader.waitUntil("the delayed refit to end") { !reader.isLineFitDelayed }
        await reader.lineFitSettled()
        XCTAssertEqual(reader.lineFitFollowUps, 1)
        let chapterTwo = try await reader.measuredFit()
        XCTAssertGreaterThan(abs(chapterTwo - chapterOne), 0.5, "the chapters share a fit; the test shows nothing")
        XCTAssertEqual(reader.lineFitExtra, chapterTwo, accuracy: 0.001, "chapter two kept chapter one's fit")
    }

    /// Task 0173 (and 0056): rotating the open book keeps the text that was
    /// at the top on the page, and a turn afterwards moves on from there.
    func testRotationKeepsTheTextAndATurnMovesOn() async throws {
        let publication = try await openFixture()
        let first = try await Reader(
            defaults: defaults, publication: publication, size: CGSize(width: 402, height: 688), initialLocation: nil)
        await first.turnForward(40)
        _ = try await first.settledPage()
        let top = try await first.topOfPage(saved: nil)
        let saved = try XCTUnwrap(first.locators.last)
        first.close()
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: CGSize(width: 402, height: 688), initialLocation: saved)

        reader.resize(to: CGSize(width: 688, height: 402))
        try await reader.waitForRelayoutRestore()
        let rotated = try await reader.settledPage()
        let probe = try await reader.topOfPage(saved: top.first)
        XCTAssertTrue(probe.savedOnPage, "rotated: \"\(top.firstText)\" is not on the page; top is \"\(probe.firstText)\"")
        XCTAssertEqual(reader.anchorInvariantFailures, 0)

        await reader.swipeForward()
        let turned = try await reader.settledPage()
        XCTAssertEqual(turned.index, rotated.index + 1)
        reader.close()
    }

    /// Task 0198: after a rotation the reader is told Readium's place in the new
    /// layout (same text, the new progression), not the one from before it,
    /// so the page label and the ink follow the new pages. Opened without a
    /// saved place: the first rotation is then the first restore.
    func testRotationDeliversThePlaceInTheNewLayout() async throws {
        try await assertRotationDeliversThePlaceInTheNewLayout(reloadingSpreads: false)
    }

    /// Task 0198 (review): a rotation to landscape also turns two-page spreads
    /// on (`spread` is `.auto`), so Readium reloads the spread and is idle
    /// again before the new one has loaded. The place passed on is still the
    /// text read, at its progression in the reloaded spread, never page 1.
    func testRotationThatReloadsTheSpreadDeliversThePlaceInTheNewLayout() async throws {
        try await assertRotationDeliversThePlaceInTheNewLayout(reloadingSpreads: true)
    }

    private func assertRotationDeliversThePlaceInTheNewLayout(reloadingSpreads: Bool) async throws {
        let publication = try await openFixture()
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: CGSize(width: 402, height: 688), initialLocation: nil)
        defer { reader.close() }
        await reader.turnForward(40)
        _ = try await reader.settledPage()
        let before = try XCTUnwrap(reader.locators.last)
        let deliveredBefore = reader.locators.count

        if reloadingSpreads {
            reader.rotate(to: CGSize(width: 688, height: 402))
        } else {
            reader.resize(to: CGSize(width: 688, height: 402))
        }
        try await reader.waitForRelayoutRestore()
        _ = try await reader.settledPage()
        let shown = try XCTUnwrap(reader.currentLocation)
        XCTAssertNotEqual(
            shown.locations.progression, before.locations.progression,
            "the rotation kept the progression; the test shows nothing")
        // Every report from the restore's end on is the place shown: not the place
        // from before, not a page read before the scroll was put back.
        let after = Array(reader.locators.dropFirst(deliveredBefore))
        let progressions = after.map { $0.locations.progression ?? -1 }
        let delivered = try XCTUnwrap(after.first, "nothing was delivered after the rotation")
        XCTAssertEqual(
            progressions, progressions.map { _ in shown.locations.progression ?? -1 },
            "delivered after the rotation: \(progressions), shown \(shown.locations.progression ?? -1)")
        XCTAssertNotNil(ContentAnchor(locator: delivered), "the delivered place has no content anchor")
        XCTAssertTrue(ReadiumEPUBReaderViewModel.isSamePlace(delivered, before), "the rotation moved the text")
        XCTAssertEqual(reader.anchorInvariantFailures, 0)
    }

    /// Task 0198: a turn into the next chapter that is still loading when the
    /// width changes lands there during the relayout restore. That chapter is the place
    /// passed on and saved, not the page the turn started from.
    func testTurnAcrossAChapterEdgeThenRotationSavesTheNewChapter() async throws {
        let publication = try await open(twoChapterBook())
        let chapterTwo = InkAnchorBuilder.normalizeHref(publication.readingOrder[1].href)
        let store = RecordingLocatorStore()
        let viewModel = ReadiumEPUBReaderViewModel(
            fileURL: URL(fileURLWithPath: "/dev/null/task0198.epub"),
            fingerprint: DocumentFingerprint(contentSHA256: String(repeating: "b", count: 64),
                                             fileByteCount: 4096, format: .epub),
            persistence: store, deviceId: "dev-1", positionSaveDebounceNs: 60_000_000_000)
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: CGSize(width: 402, height: 688),
            initialLocation: nil, onDeliver: { viewModel.save(readiumLocator: $0) })
        defer { reader.close() }
        // Chapter one's last page: chapter two's first, one page back.
        await reader.go(to: publication.readingOrder[1])
        _ = try await reader.settledPage()
        await reader.turnBackward(1)
        // Chapter one's own line fit may add a column once it is up.
        var last = try await reader.settledPage()
        for _ in 0..<3 where last.index < last.count - 1 {
            await reader.turnForward(1)
            last = try await reader.settledPage()
        }
        XCTAssertEqual(reader.currentLocation.map { InkAnchorBuilder.normalizeHref($0.href.string) },
                       InkAnchorBuilder.normalizeHref(publication.readingOrder[0].href))
        XCTAssertEqual(last.index, last.count - 1, "not on chapter one's last page")

        let deliveredBefore = reader.locators.count
        await reader.startTurnForward()
        reader.resize(to: CGSize(width: 688, height: 402))
        try await reader.waitForRelayoutRestore()
        // The app goes to the background right after: what is pending is written.
        await viewModel.onBackground()
        _ = try await reader.settledPage()
        XCTAssertEqual(reader.currentLocation.map { InkAnchorBuilder.normalizeHref($0.href.string) }, chapterTwo,
                       "the turn did not land in chapter two; the test shows nothing")
        // Not even briefly back to the page the turn left: closing then
        // would save it.
        let after = reader.locators.dropFirst(deliveredBefore).map { InkAnchorBuilder.normalizeHref($0.href.string) }
        XCTAssertFalse(after.isEmpty, "nothing was delivered after the turn")
        XCTAssertEqual(after, after.map { _ in chapterTwo }, "delivered after the turn: \(after)")

        await viewModel.closeAndFlush()
        let written = await store.savedHrefs.map { $0.map(InkAnchorBuilder.normalizeHref) }
        XCTAssertFalse(written.isEmpty, "nothing was saved")
        XCTAssertEqual(written, written.map { _ in chapterTwo }, "saved: \(written)")
    }
}

/// Records the chapter of every position written.
private actor RecordingLocatorStore: ShpindleLocatorPersisting {
    private(set) var savedHrefs: [String?] = []

    func saveShpindleLocator(
        bookFingerprintKey: String, shpindleLocator: ShpindleLocator, legacyLocator: Shpindle.Locator, deviceId: String
    ) async throws {
        savedHrefs.append(legacyLocator.epubResourceHref)
    }

    func loadShpindleLocator(bookFingerprintKey: String) async throws -> ShpindleLocator? { nil }
}

/// Task 0173: cold-reopen stress. A position is saved mid-chapter, then the
/// layout changes between the save and the reopen (or just after it) the way
/// the 0127 reports suggest: a shorter viewport (time-left bar, safe area),
/// rotation, another font size, a position synced from a tablet, typography
/// or a web font landing late. The text that was at the top of the page must
/// still be on the page. The probe is the test's own: it does not use the
/// reader's anchor code.
@MainActor
class ReadiumEPUBReopenStressTestCase: ReadiumEPUBReopenPageTestCase {
    struct Saved {
        let locator: ReadiumShared.Locator
        /// Character offset of the first visible character, in the chapter's
        /// text nodes joined as they are, and the text from there.
        let offset: Int
        let text: String
    }

    /// Opens at `size`, turns to about 40% of the chapter, and returns what the
    /// host would have saved and the text at the top of that page.
    func save(
        _ publication: Publication, size: CGSize, fontSize: CGFloat? = nil
    ) async throws -> Saved {
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: size, initialLocation: nil, fontSize: fontSize)
        defer { reader.close() }
        try await reader.waitUntil("the page to be uncovered") { !reader.isCovered }
        let start = try await reader.settledPage()
        await reader.turnForward(max(1, start.count * 2 / 5))
        _ = try await reader.settledPage()
        let probe = try await reader.topOfPage(saved: nil)
        let locator = try XCTUnwrap(reader.locators.last)
        XCTAssertNotNil(ContentAnchor(locator: locator), "the saved position has no content anchor")
        return Saved(locator: locator, offset: probe.first, text: probe.firstText)
    }

    /// Reopens `saved` and checks the saved text is on the page shown, once it
    /// has settled and after `perturb` (late layout changes) has run.
    @discardableResult
    fileprivate func assertReopenKeepsTheText(
        _ saved: Saved, publication: Publication, size: CGSize, fontSize: CGFloat? = nil,
        sameLayout: Bool = false, _ scenario: String,
        perturb: ((Reader) async throws -> Void)? = nil
    ) async throws -> Reader.TopOfPage {
        let reader = try await Reader(
            defaults: defaults, publication: publication, size: size,
            initialLocation: saved.locator, fontSize: fontSize)
        defer { reader.close() }
        var probe = try await reader.topOfPage(saved: saved.offset)
        XCTAssertEqual(probe.savedText, saved.text, "\(scenario): the chapter text moved under the probe")
        XCTAssertTrue(
            probe.savedOnPage,
            "\(scenario): saved \"\(saved.text)\" is not on the page; top is \"\(probe.firstText)\"")
        if sameLayout {
            XCTAssertEqual(probe.first, saved.offset, "\(scenario): top \"\(probe.firstText)\", saved \"\(saved.text)\"")
        }
        if let perturb {
            try await perturb(reader)
            _ = try await reader.settledPage()
            probe = try await reader.topOfPage(saved: saved.offset)
            XCTAssertTrue(
                probe.savedOnPage,
                "\(scenario), after the late change: saved \"\(saved.text)\" is not on the page; "
                    + "top is \"\(probe.firstText)\"")
        }
        // The DEBUG invariant: every restore and relayout check found the
        // anchor on the page on screen.
        if ContentAnchor(locator: saved.locator) != nil {
            XCTAssertFalse(reader.anchorChecks.isEmpty, "\(scenario): no anchor check was reported")
        }
        XCTAssertEqual(
            reader.anchorInvariantFailures, 0,
            "\(scenario): \(reader.anchorChecks.filter { !$0.isVisible })")
        return probe
    }

    func xhtmlBook(id: String, rtl: Bool = false, body: String) throws -> URL {
        let entries: [ZIPWriter.Entry] = [
            .init(name: "mimetype", data: Data("application/epub+zip".utf8)),
            .init(name: "META-INF/container.xml", data: Data("""
            <?xml version="1.0"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """.utf8)),
            .init(name: "content.opf", data: Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="id">\(id)</dc:identifier><dc:title>\(id)</dc:title>
                <dc:language>\(rtl ? "he" : "en")</dc:language>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="img" href="img.png" media-type="image/png"/>
                <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine\(rtl ? " page-progression-direction=\"rtl\"" : "")><itemref idref="c1"/></spine>
            </package>
            """.utf8)),
            .init(name: "nav.xhtml", data: Data("""
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
              <head><title>Nav</title></head>
              <body><nav epub:type="toc"><ol><li><a href="c1.xhtml">Start</a></li></ol></nav></body>
            </html>
            """.utf8)),
            // A 1x1 PNG.
            .init(name: "img.png", data: try XCTUnwrap(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))),
            .init(name: "c1.xhtml", data: Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml"\(rtl ? " dir=\"rtl\" xml:lang=\"he\" lang=\"he\"" : "")>
            <head><title>\(id)</title></head><body>\(body)</body></html>
            """.utf8)),
        ]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(id)-\(UUID().uuidString).epub")
        try ZIPWriter.createArchive(entries: entries).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Three tall images, then numbered paragraphs.
    func imagesFirstBook() throws -> URL {
        let sentence = "The quick brown fox jumps over the lazy dog, and then it rests a while. "
        let images = (1...3).map { _ in "<p><img src=\"img.png\" alt=\"\" style=\"width:100%;height:300px\"/></p>" }
        let text = (1...60).map { "<p>\($0). \(String(repeating: sentence, count: 6))</p>" }
        return try xhtmlBook(id: "task0173-images", body: (images + text).joined())
    }

    /// Right-to-left (Hebrew) text, paged right to left.
    func rtlBook() throws -> URL {
        let sentence = "השועל החום המהיר קופץ מעל הכלב העצלן, ואז הוא נח קצת. "
        let text = (1...60).map { "<p>\($0). \(String(repeating: sentence, count: 6))</p>" }
        return try xhtmlBook(id: "task0173-rtl", rtl: true, body: text.joined())
    }
}

/// Task 0173: the layout changes between the save and the reopen.
@MainActor
final class ReadiumEPUBReopenAnchorTests: ReadiumEPUBReopenStressTestCase {
    private let phone = CGSize(width: 402, height: 874)

    func testSameLayoutKeepsTheTopLine() async throws {
        let publication = try await openFixture()
        let saved = try await save(publication, size: phone)
        try await assertReopenKeepsTheText(saved, publication: publication, size: phone, sameLayout: true, "same")
    }

    /// The time-left bar or a safe-area change takes 34 pt from the page.
    func testShorterViewportKeepsTheText() async throws {
        let publication = try await openFixture()
        let saved = try await save(publication, size: phone)
        try await assertReopenKeepsTheText(
            saved, publication: publication, size: CGSize(width: phone.width, height: phone.height - 34), "shorter")
    }

    func testRotatedReopenKeepsTheText() async throws {
        let publication = try await openFixture()
        let saved = try await save(publication, size: phone)
        try await assertReopenKeepsTheText(
            saved, publication: publication, size: CGSize(width: phone.height, height: phone.width), "rotated")
    }

    func testOtherFontSizeAtOpenKeepsTheText() async throws {
        let publication = try await openFixture()
        let saved = try await save(publication, size: phone, fontSize: 20)
        try await assertReopenKeepsTheText(saved, publication: publication, size: phone, fontSize: 24, "font 20 to 24")
    }

    /// A position adopted from sync, saved on a tablet-sized page.
    func testPositionSyncedFromATabletKeepsTheText() async throws {
        let publication = try await openFixture()
        let saved = try await save(publication, size: CGSize(width: 820, height: 1180))
        try await assertReopenKeepsTheText(saved, publication: publication, size: phone, "synced from a tablet")
    }
}

/// Task 0173: layout that lands after the reopen, other books, and old positions.
@MainActor
final class ReadiumEPUBReopenLateLayoutTests: ReadiumEPUBReopenStressTestCase {
    private let phone = CGSize(width: 402, height: 874)

    /// Settings applied after the page is up (taller lines, as a late Readium
    /// CSS commit makes).
    func testTypographyAppliedLateKeepsTheText() async throws {
        let publication = try await openFixture()
        let saved = try await save(publication, size: phone)
        try await assertReopenKeepsTheText(saved, publication: publication, size: phone, "late typography") {
            try await $0.applyLateTypography()
        }
    }

    /// A web font that loads after the page is up: wider glyphs, more pages.
    func testSlowFontLoadKeepsTheText() async throws {
        let publication = try await openFixture()
        let saved = try await save(publication, size: phone)
        try await assertReopenKeepsTheText(saved, publication: publication, size: phone, "late font") {
            try await $0.applyLateFontMetrics()
        }
    }

    func testChapterStartingWithImagesKeepsTheText() async throws {
        let publication = try await open(try imagesFirstBook())
        let saved = try await save(publication, size: phone)
        try await assertReopenKeepsTheText(saved, publication: publication, size: phone, sameLayout: true, "images same")
        try await assertReopenKeepsTheText(saved, publication: publication, size: phone, fontSize: 24, "images font 24")
    }

    /// A position saved before content anchors (progression only) still
    /// opens on its page (migration: the progression is the fallback).
    func testOldPositionWithoutAnAnchorOpensOnItsPage() async throws {
        let publication = try await openFixture()
        let saved = try await save(publication, size: phone)
        let old = Saved(locator: ContentAnchor.removed(from: saved.locator), offset: saved.offset, text: saved.text)
        XCTAssertNil(ContentAnchor(locator: old.locator))
        try await assertReopenKeepsTheText(old, publication: publication, size: phone, sameLayout: true, "old position")
    }

    func testRightToLeftKeepsTheText() async throws {
        let publication = try await open(try rtlBook())
        XCTAssertEqual(publication.metadata.readingProgression, .rtl)
        let saved = try await save(publication, size: phone)
        try await assertReopenKeepsTheText(saved, publication: publication, size: phone, sameLayout: true, "rtl same")
        try await assertReopenKeepsTheText(saved, publication: publication, size: phone, fontSize: 24, "rtl font 24")
    }
}

/// What one display frame held.
private struct Frame {
    struct Page: Equatable { let index: Int; let count: Int }
    /// The column the web view is on, whether or not it can be seen.
    let loaded: Page?
    /// The same, only when it can be seen.
    let shown: Page?
    let hasInk: Bool
}

/// Task 0253: WebKit can put an older scroll offset back after a page turn, a
/// rotation or a reflow. Each test forces that by moving the scroll view (what
/// a stale offset from the UI process does) and expects the page to come back.
final class ReadiumTurnRevertTests: ReadiumEPUBReopenPageTestCase {
    private var repairs: [String] = []

    override func setUp() async throws {
        repairs = []
        PositionTrace.sink = { [weak self] in
            if $0.hasPrefix("turn-revert-repaired") { self?.repairs.append($0) }
        }
    }

    override func tearDown() async throws {
        PositionTrace.sink = nil
        try await super.tearDown()
    }

    private func openReader(turns: Int = 5) async throws -> Reader {
        let publication = try await openFixture()
        let reader = try await Reader(
            defaults: defaults, publication: publication,
            size: CGSize(width: 402, height: driftingHeights[0]), initialLocation: nil)
        try await reader.waitUntil("the page to be uncovered") { !reader.isCovered }
        for turn in 0..<turns {
            await reader.turnForward(1)
            try await reader.waitUntil("turn \(turn + 1) to be drawn") { reader.nativePage == turn + 1 }
        }
        _ = try await reader.settledPage()
        repairs = []
        return reader
    }

    private func assertShownAndReported(
        _ reader: Reader, page: Int, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let shown = try await reader.settledPage()
        XCTAssertEqual(shown.index, page, "page on screen", file: file, line: line)
        XCTAssertEqual(reader.nativePage, page, "page drawn", file: file, line: line)
        let progression = try XCTUnwrap(reader.locators.last?.locations.progression, file: file, line: line)
        XCTAssertEqual(Int((progression * Double(shown.count)).rounded()), page, "page reported", file: file, line: line)
    }

    func testATurnThatIsRevertedComesBackAndIsReported() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        await reader.turnForward(1)
        try await reader.waitUntil("the turn to be drawn") { reader.nativePage == 6 }
        reader.putScrollBack(toPage: 5)
        try await assertShownAndReported(reader, page: 6)
        XCTAssertEqual(repairs, ["turn-revert-repaired from=6 to=7 src=turn"])
    }

    /// The next turn counts from the page the reader was on, not from the older
    /// one WebKit put back.
    func testATurnAfterARevertCountsFromThePageTurnedTo() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        await reader.turnForward(1)
        try await reader.waitUntil("the turn to be drawn") { reader.nativePage == 6 }
        // In one call with the turn: no scroll event comes in between.
        await reader.scrollPage(to: 3)
        await reader.turnForward(1)
        try await assertShownAndReported(reader, page: 7)
        // WebKit may put an old offset back once more after this; also repaired.
        XCTAssertEqual(repairs.first, "turn-revert-repaired from=4 to=7 src=turn")
    }

    func testARotationThatIsRevertedComesBack() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        // By the page itself: on a busy host the test could come too late.
        await reader.scrollBackAfterResize(to: 1)
        reader.resize(to: CGSize(width: 390, height: driftingHeights[0]))
        let page = try await reader.settledPage().index
        XCTAssertGreaterThan(page, 2)
        try await assertShownAndReported(reader, page: page)
        XCTAssertTrue(repairs.contains("turn-revert-repaired from=2 to=\(page + 1) src=rotate"), "\(repairs)")
    }

    func testAFontSizeChangeThatIsRevertedComesBack() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        let count = try await reader.settledPage().count
        reader.changeFontSize(28)
        // Past the line fit, whose own relayout would put the page back anyway.
        try await reader.waitUntil("the new font size to be laid out") {
            reader.nativePageCount > count && reader.restoreFinished && !reader.isCovered
        }
        await reader.lineFitSettled()
        // The fit's inset relays the chapter out a moment later.
        let page = try await reader.settledPage(polls: 1).index
        XCTAssertGreaterThan(page, 5)
        reader.putScrollBack(toPage: 1)
        let shown = try await reader.settledPage()
        XCTAssertEqual(shown.index, page)
        XCTAssertTrue(repairs.contains { $0.hasPrefix("turn-revert-repaired from=2 ") && $0.hasSuffix(" src=reflow") },
                      "traced: \(repairs)")
    }

    /// The reader's own drag right after a turn wins.
    func testADragAfterATurnIsNotUndone() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        await reader.turnForward(1)
        try await reader.waitUntil("the turn to be drawn") { reader.nativePage == 6 }
        reader.beginDrag()
        reader.putScrollBack(toPage: 5)
        try await assertShownAndReported(reader, page: 5)
        XCTAssertEqual(repairs, [])
    }

    /// A turn back right after a turn forward is not taken for a revert.
    func testANewerTurnIsNotUndone() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        await reader.turnForward(1)
        await reader.turnBackward(2)
        try await assertShownAndReported(reader, page: 4)
        XCTAssertEqual(repairs, [])
    }

    /// WebKit putting the old offset back again and again is not fought for
    /// ever: two repairs, then the page stays and is what gets reported.
    func testRepairsAreBounded() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        await reader.turnForward(1)
        try await reader.waitUntil("the turn to be drawn") { reader.nativePage == 6 }
        await reader.scrollBackOnEveryScroll(to: 3)
        reader.putScrollBack(toPage: 3)
        try await assertShownAndReported(reader, page: 3)
        XCTAssertEqual(repairs.count, 2, "\(repairs)")
    }

    /// The same once the page's content anchor is held: it must not go on where
    /// the repairs gave up. The anchor puts the page back once (too late for
    /// the landed page), then come the two repairs.
    func testRepairsAreBoundedWhileAnAnchorIsHeld() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        await reader.scrollBackOnEveryScroll(to: 3)
        reader.putScrollBack(toPage: 3)
        try await assertShownAndReported(reader, page: 3)
        XCTAssertEqual(repairs.count, 3, "\(repairs)")
    }

    /// And right after a rotation, where the anchor is held from the start.
    func testRepairsAreBoundedAfterARotation() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        let mark = reader.locators.count
        reader.resize(to: CGSize(width: 390, height: driftingHeights[0]))
        try await reader.waitUntil("the new layout to be reported") { reader.locators.count > mark }
        await reader.landAgain()
        repairs = []
        await reader.scrollBackOnEveryScroll(to: 1)
        reader.putScrollBack(toPage: 1)
        try await assertShownAndReported(reader, page: 1)
        XCTAssertEqual(repairs.count, 2, "\(repairs)")
    }

    /// A page put back long after a rotation is not blamed on the rotation.
    func testALateRevertIsNotTracedAsTheRotation() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        reader.resize(to: CGSize(width: 390, height: driftingHeights[0]))
        let page = try await reader.settledPage().index
        repairs = []
        reader.putScrollBack(toPage: 1)
        try await assertShownAndReported(reader, page: page)
        XCTAssertEqual(repairs, ["turn-revert-repaired from=2 to=\(page + 1) src=turn"])
    }

    /// Back on the page last reported, the progression says nothing moved; the
    /// location is still read again.
    func testARepairToTheReportedPageIsReadAgain() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        var reads = 0
        reader.onLocationComputed { reads += 1 }
        await reader.landAgain()
        reader.putScrollBack(toPage: 3)
        try await assertShownAndReported(reader, page: 5)
        XCTAssertEqual(repairs.count, 1, "\(repairs)")
        XCTAssertGreaterThan(reads, 0)
    }
}

/// Task 0253: 40 instant turns right after an open, many times over. WebKit can
/// put an older scroll offset back during or after such a burst. Off unless
/// `TURN_STRESS_RUNS` is set (`TEST_RUNNER_TURN_STRESS_RUNS` for xcodebuild):
/// it measures a rate. Two classes, so two simulator clones can share the runs.
@MainActor
class ReadiumTurnRevertStressCase: ReadiumEPUBReopenPageTestCase {
    fileprivate func runBursts() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let runs = environment["TURN_STRESS_RUNS"].flatMap(Int.init), runs > 0 else {
            throw XCTSkip("set TURN_STRESS_RUNS to measure")
        }
        let publication = try await openFixture()
        let size = CGSize(width: 402, height: driftingHeights[0])
        var repairs = 0
        PositionTrace.sink = { if $0.hasPrefix("turn-revert-repaired") { repairs += 1 } }
        defer { PositionTrace.sink = nil }
        var off: [String] = []
        // Bursts during which a frame drew an earlier page than the one before.
        var flashes = 0
        for run in 1...runs {
            let reader = try await Reader(
                defaults: defaults, publication: publication, size: size, initialLocation: nil)
            try await reader.waitUntil("the page to be uncovered") { !reader.isCovered }
            await reader.recordScrolls()
            let mark = reader.frames.count
            await reader.turnForward(40)
            let page = try await reader.settledPage(polls: 5)
            let reported = reader.locators.last?.locations.progression.map { Int(($0 * Double(page.count)).rounded()) }
            if page.index != 40 || reported != page.index || reader.nativePage != page.index {
                off.append("run \(run): page \(page.index), reported \(reported ?? -1), "
                    + "native \(reader.nativePage), scrolls \(await reader.recordedScrolls())")
            }
            let drawn = reader.frames.dropFirst(mark).compactMap { $0.shown?.index }
            if zip(drawn, drawn.dropFirst()).contains(where: { $1 < $0 }) { flashes += 1 }
            reader.close()
        }
        print("TURN-STRESS runs=\(runs) off=\(off.count) repairs=\(repairs) flashes=\(flashes)")
        for line in off { print("TURN-STRESS \(line)") }
        XCTAssertTrue(off.isEmpty, "\(off.count) of \(runs) bursts ended off target")
    }
}

final class ReadiumTurnRevertStressATests: ReadiumTurnRevertStressCase {
    func testBurstsEndOnTarget() async throws { try await runBursts() }
}

final class ReadiumTurnRevertStressBTests: ReadiumTurnRevertStressCase {
    func testBurstsEndOnTarget() async throws { try await runBursts() }
}

/// Records the navigator once per display refresh, from native view state.
@MainActor
private final class FrameRecorder: NSObject {
    private(set) var frames: [Frame] = []
    private weak var root: UIView?
    private let ink: InkPageLayerModel?
    private var link: CADisplayLink?

    init(root: UIView, ink: InkPageLayerModel?) {
        self.root = root
        self.ink = ink
        super.init()
        link = CADisplayLink(target: self, selector: #selector(record))
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func record() {
        guard let root else { return }
        let webView = Self.webViews(in: root).first {
            $0.convert($0.bounds, to: root).contains(CGPoint(x: root.bounds.midX, y: root.bounds.midY))
        }
        var loaded: Frame.Page?
        var visible = false
        if let webView, webView.scrollView.bounds.width > 0 {
            let scroll = webView.scrollView
            let width = scroll.bounds.width
            let count = Int((scroll.contentSize.width / width).rounded())
            if count > 1 {
                loaded = Frame.Page(index: Int((scroll.contentOffset.x / width).rounded()), count: count)
            }
            // Readium hides the scroll view until it has placed the chapter.
            visible = scroll.alpha > 0.01 && sequence(first: webView as UIView, next: \.superview)
                .allSatisfy { !$0.isHidden && $0.alpha > 0.01 && $0.layer.mask == nil }
        }
        let hasInk = !(ink?.visibleInk().own.isEmpty ?? true)
        frames.append(Frame(loaded: loaded, shown: visible ? loaded : nil, hasInk: hasInk))
    }

    private static func webViews(in view: UIView) -> [WKWebView] {
        view.subviews.flatMap { ($0 as? WKWebView).map { [$0] } ?? webViews(in: $0) }
    }
}

private extension Array where Element: Equatable {
    func removingRepeats() -> [Element] {
        reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }
}

/// One open of the book, wired as `ReadiumNavigatorRepresentable` wires it.
@MainActor
private final class Reader {
    struct Page: Equatable { let index: Int; let count: Int; let height: Int }

    private final class Box {
        var locators: [ReadiumShared.Locator] = []
    }

    private let window: UIWindow
    fileprivate let navigator: EPUBNavigatorViewController
    fileprivate let coordinator: ReadiumReaderCoordinator
    private let box = Box()
    private var recorder: FrameRecorder?

    /// Every frame since the navigator was put on screen.
    var frames: [Frame] { recorder?.frames ?? [] }

    /// Every location the host was told about (and would save).
    var locators: [ReadiumShared.Locator] { box.locators }

    init(
        defaults: UserDefaults, publication: Publication, size: CGSize, initialLocation: ReadiumShared.Locator?,
        ink: InkPageLayerModel? = nil, settle: Bool = true, fontSize: CGFloat? = nil,
        // Long, so a loaded machine cannot uncover a chapter still loading.
        revealFallbackDelay: UInt64 = 120_000_000_000, scriptHangs: ((String) -> Bool)? = nil,
        scriptLimit: UInt64? = nil, scriptGate: (@MainActor () async -> Void)? = nil,
        onDeliver: (@MainActor @Sendable (ReadiumShared.Locator) -> Void)? = nil
    ) async throws {
        let box = self.box
        coordinator = ReadiumReaderCoordinator(
            fingerprintKey: "task0047", readerToken: UUID(),
            onLocationChange: {
                box.locators.append($0)
                onDeliver?($0)
                ink?.updateLocator(
                    href: $0.href.string, progression: $0.locations.progression,
                    position: $0.locations.position)
            },
            highlightAdapter: ReadiumDecorationHighlightAdapter())
        var typography = TypographySettings()
        if let fontSize { typography.fontSize = fontSize }
        let preferences = ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .paper, typography: typography, calibratedFontSizePt: 20)
        navigator = try EPUBNavigatorViewController(
            publication: publication, initialLocation: initialLocation,
            config: .init(
                preferences: preferences, editingActions: [],
                fontFamilyDeclarations: ReadiumEPUBReaderViewModel.bundledFontFamilyDeclarations()))
        navigator.delegate = coordinator
        coordinator.lineFitDefaults = defaults
        coordinator.scriptHangsForTests = scriptHangs
        coordinator.scriptLimitForTests = scriptLimit
        coordinator.scriptGateForTests = scriptGate
        coordinator.revealFallbackDelay = revealFallbackDelay
        coordinator.lastFitPreferences = preferences
        coordinator.typographySignature = ReaderLineFitMemory.signature(of: preferences)
        coordinator.attach(navigator: navigator, restoring: initialLocation)
        seededFit = Double(coordinator.lineFitExtra)
        if let ink { coordinator.installInkLayer(ink, on: navigator) }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        root.addChild(navigator)
        navigator.view.frame = CGRect(origin: .zero, size: size)
        root.view.addSubview(navigator.view)
        navigator.didMove(toParent: root)
        recorder = FrameRecorder(root: navigator.view, ink: ink)
        if settle { _ = try await settledPage() }
    }

    /// The fit the first layout was made with.
    private(set) var seededFit = 0.0

    var isCovered: Bool { navigator.view.layer.mask != nil }
    var restoreFinished: Bool { coordinator.restoreTask == nil && coordinator.restoreTarget == nil }
    /// Task 0173: content-anchor checks that found the anchor off the page,
    /// and every check reported.
    var anchorInvariantFailures: Int { coordinator.anchorInvariantFailuresForTests }
    var anchorChecks: [ContentAnchorCheck] { coordinator.anchorChecksForTests }

    /// A font size picked in the Display sheet, applied as the representable
    /// does, with the trace it hands the coordinator.
    @discardableResult
    func changeFontSize(_ fontSize: CGFloat) -> ReaderPerformance {
        var typography = TypographySettings()
        typography.fontSize = fontSize
        let preferences = ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .paper, typography: typography, calibratedFontSizePt: fontSize)
        let trace = ReaderPerformance(.fontSize)
        navigator.submitPreferences(preferences)
        coordinator.preferencesChanged(preferences)
        coordinator.layoutPerformance?.finish(completed: false)
        coordinator.layoutPerformance = trace
        return trace
    }

    /// A layout preference set to its default, at 20 pt: the CSS stays the same.
    func changeIgnoredLayoutPreference() -> ReaderPerformance {
        var typography = TypographySettings()
        typography.fontSize = 20
        var preferences = ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .paper, typography: typography, calibratedFontSizePt: 20)
        preferences.textNormalization = !(preferences.textNormalization ?? true)
        let trace = ReaderPerformance(.preferences)
        navigator.submitPreferences(preferences)
        coordinator.preferencesChanged(preferences)
        coordinator.layoutPerformance?.finish(completed: false)
        coordinator.layoutPerformance = trace
        return trace
    }

    /// A settings refit as `preferencesChanged` starts it, without a change.
    func startSettingsRefit() {
        coordinator.refitLines(delay: 600_000_000, afterPreferences: true)
    }

    var lateWatchTask: Task<Void, Never>? { coordinator.lineFitLateWatch }
    func setLateWatchWindow(_ window: Duration) { coordinator.lateWatchWindowForTests = window }
    func holdLineFits(_ hold: @escaping @MainActor () async -> Void) { coordinator.lineFitHoldForTests = hold }

    /// A delayed refit that is neither a rotation nor a settings change.
    func startGenericDelayedRefit() {
        coordinator.refitLines(delay: 600_000_000)
    }

    var isLineFitDelayed: Bool { coordinator.lineFitDelayPending }
    /// A location's refit is waiting for the delayed one.
    var isRefitHeld: Bool { coordinator.lineFitGate.heldImmediate }
    var currentChapter: String? { coordinator.lastRenderedHref }
    var lineFitFollowUps: Int { coordinator.lineFitFollowUpsForTests }
    var lateTypographyRefits: Int { coordinator.lateTypographyRefitsForTests }
    var lineFitRuns: [LineFitRunRecord] { coordinator.lineFitRunsForTests }
    var lineFitExtra: CGFloat { coordinator.lineFitExtra }

    /// Until the page stops mutating: late reflow/layout events from an earlier
    /// change would otherwise count as a layout change for the next settings fit
    /// (its baseline is the bridge's latest sample). Asks the page for a fresh
    /// sample (a new bridge generation) and repeats until a round brings no new
    /// mutations since the one before.
    func bridgeQuiet() async throws {
        func latest() -> ReaderBridgeMessage? {
            ReadiumReaderCoordinator.pageWebView(in: navigator.view).flatMap { coordinator.readerBridge.sample(in: $0)?.message }
        }
        for _ in 0..<20 {
            let before = latest()
            guard let generation = coordinator.bumpBridgeGeneration() else { return }
            try await waitUntil("a fresh bridge sample") { (latest()?.generation ?? -1) >= generation }
            // waitUntil records a failure on timeout but does not throw: stop instead of spinning on.
            guard let sample = latest(), sample.generation >= generation else { return }
            if let before, !sample.hasLayoutChange(since: before) { return }
        }
        XCTFail("the page kept changing layout")
    }

    /// Until no line fit is running or about to start.
    func lineFitSettled() async {
        var generation: Int?
        while generation != coordinator.lineFitGeneration {
            generation = coordinator.lineFitGeneration
            await coordinator.lineFitTask?.value
        }
    }

    /// A fresh pull of the fit for the chapter on screen.
    func measuredFit() async throws -> CGFloat {
        var fit: CGFloat?
        if case let .measured(extra) = await coordinator.measureLineFit(of: navigator) { fit = extra }
        return try XCTUnwrap(fit, "the page could not be measured")
    }

    /// Readium's own move to `link`, which reports the location as a turn does.
    func go(to link: ReadiumShared.Link) async {
        _ = await navigator.go(to: link, options: NavigatorGoOptions(animated: false))
    }

    /// Taller lines, then a change to the root element's style, as a Readium
    /// CSS commit makes. Inline and important to outrank ReadiumCSS.
    func applyLateTypography() async throws {
        let result = await navigator.evaluateJavaScript("""
            (function(){document.querySelectorAll('p').forEach(function(p){
            p.style.setProperty('line-height','2.3','important')});
            document.documentElement.style.setProperty('--vr-late-typography','1');return 1})()
            """)
        if case let .failure(error) = result { throw error }
    }

    /// The page on screen in text terms (task 0173). Offsets count the
    /// characters of the chapter's text nodes joined as they are.
    struct TopOfPage {
        /// The first character drawn on the page.
        let first: Int
        let firstText: String
        /// Whether the character at the saved offset is on the page.
        let savedOnPage: Bool
        let savedText: String
    }

    func topOfPage(saved: Int?) async throws -> TopOfPage {
        let result = await navigator.evaluateJavaScript("""
            (() => {
                const vw = window.innerWidth;
                const skipped = n => {
                    for (let e = n.parentElement; e; e = e.parentElement) {
                        if (['SCRIPT', 'STYLE', 'HEAD'].includes(e.tagName.toUpperCase())) return true;
                    }
                    return false;
                };
                const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
                const nodes = [], starts = [];
                let total = 0, node;
                while ((node = walker.nextNode())) {
                    if (skipped(node)) continue;
                    nodes.push(node); starts.push(total); total += node.data.length;
                }
                const range = document.createRange();
                const box = (n, i) => {
                    range.setStart(n, i); range.setEnd(n, i + 1);
                    for (const r of range.getClientRects()) if (r.width > 0 || r.height > 0) return r;
                    return null;
                };
                const onPage = r => { const x = (r.left + r.right) / 2; return x >= 0 && x < vw; };
                const text = nodes.map(n => n.data).join('');
                const at = o => {
                    let k = 0;
                    while (k + 1 < nodes.length && starts[k + 1] <= o) k++;
                    return [nodes[k], o - starts[k]];
                };
                // The first non-space character drawn inside the viewport.
                let first = -1;
                for (let k = 0; k < nodes.length && first < 0; k++) {
                    range.selectNodeContents(nodes[k]);
                    if (!Array.from(range.getClientRects()).some(onPage)) continue;
                    for (let i = 0; i < nodes[k].length; i++) {
                        if (/\\s/.test(nodes[k].data[i])) continue;
                        const r = box(nodes[k], i);
                        if (r && onPage(r)) { first = starts[k] + i; break; }
                    }
                }
                const snippet = o => o < 0 ? '' : text.slice(o, o + 40).replace(/\\s+/g, ' ');
                const saved = \(saved.map(String.init) ?? "null");
                let savedOnPage = false;
                if (saved !== null && saved < total) {
                    let o = saved;
                    while (o < total && /\\s/.test(text[o])) o++;
                    const [n, i] = at(o);
                    const r = box(n, i);
                    savedOnPage = !!r && onPage(r);
                }
                return [first, snippet(first), savedOnPage, saved === null ? '' : snippet(saved)];
            })()
            """)
        guard case let .success(value) = result, let fields = value as? [Any], fields.count == 4,
              let first = (fields[0] as? NSNumber)?.intValue, first >= 0,
              let firstText = fields[1] as? String, let savedOnPage = fields[2] as? Bool,
              let savedText = fields[3] as? String
        else { throw CocoaError(.coderReadCorrupt, userInfo: [NSDebugDescriptionErrorKey: "top-of-page probe: \(result)"]) }
        return TopOfPage(first: first, firstText: firstText, savedOnPage: savedOnPage, savedText: savedText)
    }

    /// Wider glyphs, as when a web font replaces its fallback after the page
    /// is up. Inline and important to outrank ReadiumCSS.
    func applyLateFontMetrics() async throws {
        let result = await navigator.evaluateJavaScript("""
            (function(){document.body.style.setProperty('letter-spacing','0.12em','important');return 1})()
            """)
        if case let .failure(error) = result { throw error }
    }

    /// A device rotation: the new size, and the size change Readium hears from
    /// `viewWillTransition(to:with:)` on a device, which turns two-page
    /// spreads on or off and reloads them (task 0198).
    func rotate(to size: CGSize) {
        resize(to: size)
        navigator.viewWillAppear(false)
    }

    func resize(to size: CGSize) {
        window.frame = CGRect(origin: .zero, size: size)
        navigator.view.frame = CGRect(origin: .zero, size: size)
        window.layoutIfNeeded()
    }

    /// Readium's place now (task 0198).
    var currentLocation: ReadiumShared.Locator? { navigator.currentLocation }

    /// Starts a forward turn and returns once Readium is moving, without
    /// waiting for it to land (task 0198).
    func startTurnForward() async {
        @MainActor final class Flag { var started = false }
        let flag = Flag()
        Task { @MainActor [navigator] in
            flag.started = true
            _ = await navigator.goForward(options: NavigatorGoOptions(animated: false))
        }
        while !flag.started { await Task.yield() }
    }

    /// The reader's own page turn, as a swipe or tap makes it.
    func swipeForward() async {
        coordinator.goToNextPage()
        await coordinator.pageTurns?.waitUntilIdle()
    }

    /// After a width change: the relayout restore it started (the place is
    /// passed on again once the anchor is back in the new layout) has ended.
    /// Task 0212: the page is never covered meanwhile (0056's cover is gone).
    func waitForRelayoutRestore(file: StaticString = #filePath, line: UInt = #line) async throws {
        XCTAssertFalse(restoreFinished, "the width change started no relayout restore", file: file, line: line)
        try await waitUntil("the relayout restore to end") { restoreFinished || isCovered }
        XCTAssertFalse(isCovered, "a relayout covered the page", file: file, line: line)
    }

    func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("timed out waiting for \(what)")
    }

    func turnBackward(_ count: Int) async {
        for _ in 0..<count {
            _ = await navigator.goBackward(options: NavigatorGoOptions(animated: false))
        }
    }

    /// Task 0253: every page a scroll event of the web page found from now on.
    func recordScrolls() async {
        _ = await navigator.evaluateJavaScript("""
            (() => { const t0 = performance.now(); window.__scrolls = [];
            window.addEventListener('scroll', () => window.__scrolls.push(
                Math.round(performance.now() - t0) + ':' + Math.round(window.scrollX / window.innerWidth)));
            return 1 })()
            """)
    }

    func recordedScrolls() async -> String {
        let result = await navigator.evaluateJavaScript("window.__scrolls.join(' ')")
        return (try? result.get()) as? String ?? "?"
    }

    /// An older offset put back by the UI process, with no turn or drag.
    func putScrollBack(toPage page: Int) {
        guard let scroll else { return XCTFail("no page on screen") }
        scroll.contentOffset = CGPoint(x: CGFloat(page) * scroll.bounds.width, y: 0)
    }

    /// The same, in the web page itself.
    func scrollPage(to page: Int) async {
        _ = await navigator.evaluateJavaScript(
            "window.scrollTo({ left: \(page) * window.innerWidth, behavior: 'instant' }); 1")
    }

    /// The same, a moment after the next resize has been laid out.
    func scrollBackAfterResize(to page: Int) async {
        _ = await navigator.evaluateJavaScript("""
            window.addEventListener('resize', () => setTimeout(() =>
                window.scrollTo({ left: \(page) * window.innerWidth, behavior: 'instant' }), 150), { once: true }); 1
            """)
    }

    /// A WebKit that insists: each scroll away from `page` is put back there.
    func scrollBackOnEveryScroll(to page: Int) async {
        _ = await navigator.evaluateJavaScript("""
            window.addEventListener('scroll', () => requestAnimationFrame(() => {
                if (Math.round(window.scrollX / window.innerWidth) !== \(page)) {
                    window.scrollTo({ left: \(page) * window.innerWidth, behavior: 'instant' });
                }
            })); 1
            """)
    }

    /// The page on screen counts as just landed on, however slow the host was.
    func landAgain() async {
        _ = await navigator.evaluateJavaScript("window.__vrAnchor.landed(); 1")
    }

    func onLocationComputed(_ body: @escaping () -> Void) {
        navigator.didComputeLocation = { _, _ in body() }
    }

    /// The finger starts moving the page.
    func beginDrag() {
        guard let scroll else { return XCTFail("no page on screen") }
        scroll.delegate?.scrollViewWillBeginDragging?(scroll)
    }

    private var scroll: UIScrollView? {
        ReadiumReaderCoordinator.pageWebView(in: navigator.view)?.scrollView
    }

    var nativePageCount: Int {
        guard let scroll, scroll.bounds.width > 0 else { return 0 }
        return Int((scroll.contentSize.width / scroll.bounds.width).rounded())
    }

    /// The page the scroll view (what is drawn) is on, as opposed to the web page's.
    var nativePage: Int {
        guard let scroll, scroll.bounds.width > 0 else { return -1 }
        return Int((scroll.contentOffset.x / scroll.bounds.width).rounded())
    }

    func turnForward(_ count: Int) async {
        for _ in 0..<count {
            _ = await navigator.goForward(options: NavigatorGoOptions(animated: false))
        }
    }

    /// The column on screen, once it has held still for two seconds (`polls` of 250 ms).
    func settledPage(polls: Int = 8) async throws -> Page {
        var last: Page?
        var stable = 0
        for _ in 0..<120 {
            try await Task.sleep(nanoseconds: 250_000_000)
            let result = await navigator.evaluateJavaScript(
                "[Math.round(window.scrollX/window.innerWidth),"
                    + "Math.round(document.scrollingElement.scrollWidth/window.innerWidth),"
                    + "window.innerHeight]")
            guard case let .success(value) = result, let numbers = value as? [NSNumber],
                  numbers.count == 3, !box.locators.isEmpty else { continue }
            let page = Page(index: numbers[0].intValue, count: numbers[1].intValue, height: numbers[2].intValue)
            stable = page == last ? stable + 1 : 0
            last = page
            if stable >= polls { return page }
        }
        return try XCTUnwrap(last, "the page never rendered")
    }

    /// Task 0252: anchor reads during which the scroll was jumped back.
    private(set) var jumpBacks = 0

    /// The page (0-based) it was jumped back from.
    private(set) var jumpedFrom: Int?

    /// In the next location update past page `other` (0-based), scrolls the web
    /// page back to `other` before each of the first `reads` anchor reads, and
    /// to its page again before the next read or when the update is computed.
    func jumpBack(toPage other: Int, duringReads reads: Int) {
        var isDone = false
        func scroll(to page: Int) async {
            _ = await navigator.evaluateJavaScript(
                "window.scrollTo({ left: \(page) * window.innerWidth, behavior: 'instant' }); 1")
        }
        navigator.willReadContentAnchor = { [weak self] _ in
            guard let self, !isDone else { return }
            if self.jumpBacks == 0 {
                let shown = await self.navigator.evaluateJavaScript("Math.round(window.scrollX / window.innerWidth)")
                guard case let .success(value) = shown, let page = (value as? NSNumber)?.intValue, page > other else { return }
                self.jumpedFrom = page
            }
            guard let page = self.jumpedFrom else { return }
            if self.jumpBacks < reads {
                self.jumpBacks += 1
                // Task 0253: the page script undoes a jump-back for a moment
                // after a turn; this is one it no longer watches for.
                _ = await self.navigator.evaluateJavaScript("window.__vrAnchor.unstick(); 1")
                await scroll(to: other)
            } else {
                await scroll(to: page)
            }
        }
        navigator.didComputeLocation = { [weak self] _, _ in
            guard let self, self.jumpBacks > 0, !isDone, let page = self.jumpedFrom else { return }
            isDone = true
            Task { await scroll(to: page) }
        }
    }

    /// The page (0-based) `anchor` is on in the live layout.
    func page(of anchor: ContentAnchor) async throws -> Int {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: anchor.json), as: UTF8.self)
        let result = await navigator.evaluateJavaScript("window.__vrAnchor.resolve(\(json)).page")
        guard case let .success(value) = result, let page = value as? NSNumber else {
            throw CocoaError(.coderReadCorrupt, userInfo: [NSDebugDescriptionErrorKey: "anchor page: \(result)"])
        }
        return page.intValue
    }

    func close() {
        navigator.willReadContentAnchor = nil
        navigator.didComputeLocation = nil
        recorder?.stop()
        coordinator.detach()
        navigator.willMove(toParent: nil)
        navigator.view.removeFromSuperview()
        navigator.removeFromParent()
        window.isHidden = true
        window.rootViewController = nil
    }
}
#endif


/// Holds page scripts until `open()`.
@MainActor
private final class ScriptGate {
    private var isOpen: Bool
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Scripts held now.
    var waiting: Int { waiters.count }

    init(open: Bool = false) { isOpen = open }

    func close() { isOpen = false }

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let held = waiters
        waiters = []
        for waiter in held { waiter.resume() }
    }
}
