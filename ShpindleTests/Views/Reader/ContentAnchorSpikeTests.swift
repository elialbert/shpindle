// Purpose: Task 0173 spike — measures three ways of reopening an EPUB at its
// saved place, on a real Readium navigator, with the layout perturbed between
// save and reopen:
//  - progression: Readium's own `initialLocation` (what the app restores today,
//    without the app's cover and refit machinery);
//  - appAnchor: the content anchor resolved by app-side JS once Readium has
//    shown the spread, then Readium `go` to the live page, under a cover;
//  - readiumAnchor: the anchor handed to Readium in `initialLocation`. On stock
//    Readium it is ignored (same as progression); on the patched local copy
//    (scripts/spike-0173-readium.sh) Readium resolves it before first paint.
// Prints one `SPIKE0173 {json}` line per measurement; docs/spikes/0173-content-anchor.md
// has the numbers. Skipped unless SHPINDLE_SPIKE_0173=1 (a measurement, not a gate).

#if canImport(UIKit)
import XCTest
import UIKit
import WebKit
import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

@MainActor
final class ContentAnchorSpikeTests: XCTestCase {

    enum Arm: String, CaseIterable { case progression, appAnchor, readiumAnchor }

    struct Setup: Equatable {
        var size = CGSize(width: 402, height: 874)
        var fontSize: CGFloat = 20
    }

    enum After: String { case none, lateFont, lateCSS }

    struct Scenario {
        let name: String
        var save = Setup()
        var reopen = Setup()
        var after: After = .none
        var dropAnchor = false
    }

    private var enabled: Bool {
        ProcessInfo.processInfo.environment["SHPINDLE_SPIKE_0173"] == "1"
            || FileManager.default.fileExists(atPath: NSTemporaryDirectory() + "spike-0173")
    }

    private func emit(_ fields: [String: Any]) {
        var fields = fields
        fields["readiumPatched"] = Self.patched
        if let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) {
            let line = "SPIKE0173 " + String(decoding: data, as: UTF8.self)
            print(line)
            // A host path (the simulator shares the Mac's file system).
            if let out = ProcessInfo.processInfo.environment["SHPINDLE_SPIKE_0173_OUT"],
               let handle = FileHandle(forWritingAtPath: out) ?? {
                   FileManager.default.createFile(atPath: out, contents: nil)
                   return FileHandle(forWritingAtPath: out)
               }() {
                handle.seekToEndOfFile()
                handle.write(Data((line + "\n").utf8))
                try? handle.close()
            }
        }
    }

    static var patched = false

    // MARK: - Tests

    func testReopenAccuracyAndTimeToCorrectPage() async throws {
        try XCTSkipUnless(enabled, "measurement only: set SHPINDLE_SPIKE_0173=1")
        let book = try await open(try fixture("long-chapter"))
        let scenarios: [Scenario] = [
            Scenario(name: "same"),
            Scenario(name: "shorter", reopen: Setup(size: CGSize(width: 402, height: 840))),
            Scenario(name: "rotated", reopen: Setup(size: CGSize(width: 874, height: 402))),
            Scenario(name: "fontAtOpen", reopen: Setup(fontSize: 22)),
            Scenario(name: "lateFont", after: .lateFont),
            Scenario(name: "lateCSS", after: .lateCSS),
            Scenario(name: "syncFromTablet", save: Setup(size: CGSize(width: 820, height: 1180))),
            Scenario(name: "noAnchor", dropAnchor: true),
        ]
        try await run(book: "long-chapter", publication: book, scenarios: scenarios)
    }

    func testOtherBooks() async throws {
        try XCTSkipUnless(enabled, "measurement only: set SHPINDLE_SPIKE_0173=1")
        let scenarios = [Scenario(name: "same"), Scenario(name: "fontAtOpen", reopen: Setup(fontSize: 22))]
        try await run(book: "imagesFirst", publication: try await open(try imagesFirstBook()), scenarios: scenarios)
        try await run(book: "rtl", publication: try await open(try fixture("mini-rtl")), scenarios: scenarios)
        try await run(book: "bigChapter", publication: try await open(try bigChapterBook()), scenarios: scenarios)
    }

    func testFixedLayoutStillOpens() async throws {
        try XCTSkipUnless(enabled, "measurement only: set SHPINDLE_SPIKE_0173=1")
        let publication = try await open(try fixedLayoutBook(pages: 4))
        let target = ReadiumShared.Locator(
            href: publication.readingOrder[2].url(), mediaType: .xhtml, locations: .init(progression: 0))
        for arm in Arm.allCases {
            let start = ContinuousClock.now
            let reader = try await SpikeReader(publication: publication, setup: Setup(), initialLocation: target)
            try await reader.waitUntil("spread shown") { reader.isShown }
            let shownMs = start.duration(to: .now).ms
            try await reader.waitUntil("location") { !reader.locations.isEmpty }
            emit(["kind": "fxl", "arm": arm.rawValue, "shownMs": shownMs,
                  "href": reader.locations.last?.href.string ?? ""])
            XCTAssertEqual(reader.locations.last?.href.string, target.href.string)
            reader.close()
        }
    }

    /// Chapter load from the start, and page turns with and without a save.
    func testChapterLoadAndPageTurns() async throws {
        try XCTSkipUnless(enabled, "measurement only: set SHPINDLE_SPIKE_0173=1")
        for (name, url) in [("long-chapter", try fixture("long-chapter")), ("bigChapter", try bigChapterBook())] {
            let publication = try await open(url)
            for rep in 1...3 {
                for inject in [false, true] {
                    let start = ContinuousClock.now
                    let reader = try await SpikeReader(
                        publication: publication, setup: Setup(), initialLocation: nil, injectAnchor: inject)
                    try await reader.waitUntil("spread shown") { reader.isShown }
                    let shownMs = start.duration(to: .now).ms
                    emit(["kind": "chapterLoad", "book": name, "rep": rep, "anchorScript": inject, "shownMs": shownMs])
                    reader.close()
                }
            }
            let reader = try await SpikeReader(publication: publication, setup: Setup(), initialLocation: nil)
            try await reader.waitUntil("spread shown") { reader.isShown }
            _ = try await reader.settledPage()
            var turns: [Double] = []
            var captures: [Double] = []
            var captureJS: [Double] = []
            for _ in 0..<30 {
                let t = ContinuousClock.now
                _ = await reader.navigator.goForward(options: NavigatorGoOptions(animated: false))
                turns.append(t.duration(to: .now).ms)
                let c = ContinuousClock.now
                let captured = try await reader.js("return __vrAnchor.capture()") as? [String: Any]
                captures.append(c.duration(to: .now).ms)
                captureJS.append((captured?["ms"] as? Double) ?? -1)
            }
            let stats = try await reader.js("return __vrAnchor.stats()") as? [String: Any] ?? [:]
            emit(["kind": "pageTurn", "book": name, "turnMs": turns, "captureRoundTripMs": captures,
                  "captureJSMs": captureJS, "stats": stats])
            reader.close()
        }
    }

    // MARK: - Runner

    private struct Saved {
        let locator: ReadiumShared.Locator
        let anchor: ContentAnchor
        let page: Int
    }

    private func run(book: String, publication: Publication, scenarios: [Scenario]) async throws {
        var saves: [String: Saved] = [:]
        for scenario in scenarios {
            let key = "\(scenario.save.size.width)x\(scenario.save.size.height)@\(scenario.save.fontSize)"
            let saved: Saved
            if let cached = saves[key] {
                saved = cached
            } else {
                saved = try await save(publication: publication, setup: scenario.save)
                saves[key] = saved
                emit(["kind": "save", "book": book, "setup": key, "page": saved.page,
                      "offset": saved.anchor.offset, "length": saved.anchor.length,
                      "progression": saved.locator.locations.progression ?? -1])
            }
            for rep in 1...2 {
                for arm in Arm.allCases {
                    var fields = try await reopen(publication: publication, saved: saved, scenario: scenario, arm: arm)
                    fields["kind"] = "reopen"
                    fields["book"] = book
                    fields["scenario"] = scenario.name
                    fields["arm"] = arm.rawValue
                    fields["rep"] = rep
                    emit(fields)
                }
            }
        }
    }

    /// Opens at the chapter start, reads to about the middle, and saves.
    private func save(publication: Publication, setup: Setup) async throws -> Saved {
        let reader = try await SpikeReader(publication: publication, setup: setup, initialLocation: nil)
        defer { reader.close() }
        try await reader.waitUntil("spread shown") { reader.isShown }
        let first = try await reader.settledPage()
        for _ in 0..<max(1, first.count * 2 / 5) {
            _ = await reader.navigator.goForward(options: NavigatorGoOptions(animated: false))
        }
        let page = try await reader.settledPage()
        // Readium reports a location 0.3 s after the scroll ends.
        try await reader.waitUntil("the location of the page") {
            guard let p = reader.locations.last?.locations.progression else { return false }
            return Int((p * Double(page.count)).rounded()) == page.index
        }
        let captured = try await reader.js("return __vrAnchor.capture()")
        let anchor = try XCTUnwrap(ContentAnchor(json: captured))
        let locator = try XCTUnwrap(reader.locations.last)
        return Saved(locator: locator, anchor: anchor, page: page.index)
    }

    private func reopen(
        publication: Publication, saved: Saved, scenario: Scenario, arm: Arm
    ) async throws -> [String: Any] {
        let anchor = saved.anchor
        let base = saved.locator.copy(locations: { $0.otherLocations = [:] })
        let initial = (arm == .readiumAnchor && !scenario.dropAnchor) ? anchor.attached(to: base) : base
        let start = ContinuousClock.now
        let reader = try await SpikeReader(
            publication: publication, setup: scenario.reopen, initialLocation: initial,
            cover: arm == .appAnchor)
        defer { reader.close() }
        var fields: [String: Any] = [:]
        try await reader.waitUntil("spread loaded") { reader.isLoadedUnderCover }
        fields["readiumShownMs"] = start.duration(to: .now).ms
        Self.patched = (try? await reader.js("return !!window.__vrAnchorReadium")) as? Bool ?? false
        if arm == .appAnchor {
            if !scenario.dropAnchor {
                let r = try await reader.js(
                    "return await __vrAnchor.restore(a, {move: false})", ["a": anchor.json]) as? [String: Any]
                fields["resolveJSMs"] = r?["ms"] ?? -1
                fields["restoreJSMs"] = r?["totalMs"] ?? -1
                if let r, let page = r["page"] as? Int, let progression = r["progression"] as? Double,
                   page != (try await reader.currentPage()) {
                    let go = ContinuousClock.now
                    _ = await reader.navigator.go(
                        to: base.copy(locations: { $0.progression = progression }),
                        options: NavigatorGoOptions(animated: false))
                    fields["goMs"] = go.duration(to: .now).ms
                }
            }
            reader.uncover()
        }
        fields["revealMs"] = start.duration(to: .now).ms
        let page = try await reader.settledPage()
        var check = try await reader.js("return __vrAnchor.check(a)", ["a": anchor.json]) as? [String: Any] ?? [:]
        fields["finalPage"] = page.index
        fields["pageCount"] = page.count
        fields["anchorVisible"] = check["visible"] ?? NSNull()
        fields["anchorPage"] = check["page"] ?? NSNull()
        if let first = check["firstVisible"] as? Int { fields["topDrift"] = anchor.offset - first }
        fields.merge(reader.frameStats(endsCorrect: check["visible"] as? Bool == true, since: start)) { $1 }

        if scenario.after != .none {
            switch scenario.after {
            case .lateFont: reader.applyFontSize(scenario.reopen.fontSize + 2)
            case .lateCSS:
                _ = try await reader.js(
                    "document.querySelectorAll('p').forEach(p => p.style.setProperty('letter-spacing', '0.6px', 'important')); return 1")
            case .none: break
            }
            let after = try await reader.settledPage()
            check = try await reader.js("return __vrAnchor.check(a)", ["a": anchor.json]) as? [String: Any] ?? [:]
            fields["afterRelayoutPage"] = after.index
            fields["afterRelayoutAnchorVisible"] = check["visible"] ?? NSNull()
            fields["afterRelayoutAnchorPage"] = check["page"] ?? NSNull()
        }
        return fields
    }

    // MARK: - Fixtures

    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "epub", subdirectory: "DebugFixtures"))
    }

    private func open(_ url: URL) async throws -> Publication {
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case let .ready(publication) = viewModel.state else { throw CocoaError(.fileReadCorruptFile) }
        return publication
    }

    private func book(id: String, chapters: [(String, Data)], extra: [ZIPWriter.Entry] = [],
                      fixed: Bool = false) throws -> URL {
        let manifest = chapters.map { "<item id=\"\($0.0)\" href=\"\($0.0).xhtml\" media-type=\"application/xhtml+xml\"/>" }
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
                <dc:identifier id="id">\(id)</dc:identifier><dc:title>\(id)</dc:title><dc:language>en</dc:language>
                \(fixed ? "<meta property=\"rendition:layout\">pre-paginated</meta>" : "")
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="img" href="img.png" media-type="image/png"/>
                \(manifest.joined())
              </manifest>
              <spine>\(chapters.map { "<itemref idref=\"\($0.0)\"/>" }.joined())</spine>
            </package>
            """.utf8)),
            .init(name: "nav.xhtml", data: Data("""
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
              <head><title>Nav</title></head>
              <body><nav epub:type="toc"><ol><li><a href="\(chapters[0].0).xhtml">Start</a></li></ol></nav></body>
            </html>
            """.utf8)),
            // A 1x1 PNG.
            .init(name: "img.png", data: Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!),
        ]
        entries += chapters.map { .init(name: "\($0.0).xhtml", data: $0.1) }
        entries += extra
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(id)-\(UUID().uuidString).epub")
        try ZIPWriter.createArchive(entries: entries).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func xhtml(_ title: String, _ body: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>\(title)</title></head>
        <body>\(body)</body></html>
        """.utf8)
    }

    private let sentence = "The quick brown fox jumps over the lazy dog, and then it rests a while. "

    private func imagesFirstBook() throws -> URL {
        let images = (1...3).map { _ in "<p><img src=\"img.png\" alt=\"\" style=\"width:100%;height:300px\"/></p>" }
        let text = (1...60).map { "<p>\($0). \(String(repeating: sentence, count: 6))</p>" }
        return try book(id: "spike0173-images", chapters: [("c1", xhtml("Images", (images + text).joined()))])
    }

    /// About 400 KB of text in one chapter.
    private func bigChapterBook() throws -> URL {
        let text = (1...900).map { "<p>\($0). \(String(repeating: sentence, count: 6))</p>" }
        return try book(id: "spike0173-big", chapters: [("c1", xhtml("Big", text.joined()))])
    }

    private func fixedLayoutBook(pages: Int) throws -> URL {
        let chapters = (1...pages).map { n in
            ("p\(n)", Data("""
            <html xmlns="http://www.w3.org/1999/xhtml">
              <head><title>p\(n)</title><meta name="viewport" content="width=600, height=800"/></head>
              <body><p>Page \(n)</p></body>
            </html>
            """.utf8))
        }
        return try book(id: "spike0173-fixed", chapters: chapters, fixed: true)
    }
}

private extension Duration {
    var ms: Double { Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15 }
}

// MARK: - A lean reader: the navigator with no app restore machinery.

@MainActor
private final class SpikeDelegate: NSObject, EPUBNavigatorDelegate {
    var locations: [ReadiumShared.Locator] = []
    let injectAnchor: Bool

    init(injectAnchor: Bool) { self.injectAnchor = injectAnchor }

    func navigator(_ navigator: Navigator, locationDidChange locator: ReadiumShared.Locator) {
        locations.append(locator)
    }

    func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}

    func navigator(_ navigator: EPUBNavigatorViewController, setupUserScripts userContentController: WKUserContentController) {
        guard injectAnchor else { return }
        userContentController.addUserScript(WKUserScript(
            source: ContentAnchorScript.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }
}

@MainActor
private final class SpikeReader {
    struct Page: Equatable { let index: Int; let count: Int }
    struct Frame { let at: ContinuousClock.Instant; let shown: Bool; let page: Int? }

    let navigator: EPUBNavigatorViewController
    private let delegate: SpikeDelegate
    private let window: UIWindow
    private var link: CADisplayLink?
    private var frames: [Frame] = []
    private var setup: ContentAnchorSpikeTests.Setup
    private lazy var ticker = Ticker { [weak self] in self?.record() }

    var locations: [ReadiumShared.Locator] { delegate.locations }

    init(publication: Publication, setup: ContentAnchorSpikeTests.Setup, initialLocation: ReadiumShared.Locator?,
         cover: Bool = false, injectAnchor: Bool = true) async throws {
        self.setup = setup
        delegate = SpikeDelegate(injectAnchor: injectAnchor)
        navigator = try EPUBNavigatorViewController(
            publication: publication, initialLocation: initialLocation,
            config: .init(
                preferences: Self.preferences(fontSize: setup.fontSize), editingActions: [],
                fontFamilyDeclarations: ReadiumEPUBReaderViewModel.bundledFontFamilyDeclarations()))
        navigator.delegate = delegate
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: setup.size)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        if cover { navigator.view.layer.mask = CALayer() }
        root.addChild(navigator)
        navigator.view.frame = CGRect(origin: .zero, size: setup.size)
        root.view.addSubview(navigator.view)
        navigator.didMove(toParent: root)
        link = CADisplayLink(target: ticker, selector: #selector(Ticker.tick))
        link?.add(to: .main, forMode: .common)
    }

    static func preferences(fontSize: CGFloat) -> EPUBPreferences {
        var typography = TypographySettings()
        typography.fontSize = fontSize
        return ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .paper, typography: typography, calibratedFontSizePt: fontSize)
    }

    private var webView: WKWebView? { ReadiumReaderCoordinator.onScreenWebView(in: navigator.view) }

    /// Readium has placed the chapter and shown it (under any cover).
    var isLoadedUnderCover: Bool {
        guard let webView, !webView.isLoading else { return false }
        return webView.scrollView.alpha > 0.01
    }

    var isShown: Bool { isLoadedUnderCover && navigator.view.layer.mask == nil }

    func uncover() { navigator.view.layer.mask = nil }

    private func record() {
        var page: Int?
        if let scroll = webView?.scrollView, scroll.bounds.width > 0 {
            page = Int((abs(scroll.contentOffset.x) / scroll.bounds.width).rounded())
        }
        frames.append(Frame(at: .now, shown: isShown, page: page))
    }

    /// Time to the first shown frame, to the first shown frame of the page the
    /// reader stays on (when that page holds the anchor), and how many shown
    /// frames had another page first. Pages are counted in scroll-view terms.
    func frameStats(endsCorrect: Bool, since start: ContinuousClock.Instant) -> [String: Any] {
        let shown = frames.filter(\.shown)
        guard let firstShown = shown.first, let correctPage = shown.last?.page else {
            return ["firstShownMs": NSNull()]
        }
        var lastWrong: Int?
        for (i, frame) in shown.enumerated() where frame.page != correctPage { lastWrong = i }
        let correctFrom = lastWrong.map { $0 + 1 } ?? 0
        let wrong = shown.prefix(correctFrom).count
        let distinct = shown.prefix(correctFrom).compactMap(\.page).reduce(into: [Int]()) {
            if $0.last != $1 { $0.append($1) }
        }
        return [
            "firstShownMs": start.duration(to: firstShown.at).ms,
            "firstCorrectMs": endsCorrect ? start.duration(to: shown[correctFrom].at).ms : NSNull(),
            "wrongFramesShown": wrong,
            "wrongPagesShown": distinct,
        ]
    }

    func js(_ script: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        guard let webView else { throw CocoaError(.featureUnsupported) }
        return try await webView.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page)
    }

    func currentPage() async throws -> Int {
        (try await js("return Math.round(Math.abs(window.scrollX) / innerWidth)") as? Int) ?? -1
    }

    func applyFontSize(_ size: CGFloat) {
        navigator.submitPreferences(Self.preferences(fontSize: size))
    }

    func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<1500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out waiting for \(what)")
        throw CancellationError()
    }

    /// The page on screen once it has held still for a second.
    func settledPage() async throws -> Page {
        var last: Page?
        var stable = 0
        for _ in 0..<150 {
            try await Task.sleep(for: .milliseconds(100))
            guard let value = try? await js(
                "return [Math.round(Math.abs(window.scrollX)/innerWidth), Math.round(document.scrollingElement.scrollWidth/innerWidth)]"
            ) as? [Int], value.count == 2 else { continue }
            let page = Page(index: value[0], count: value[1])
            stable = page == last ? stable + 1 : 0
            last = page
            if stable >= 10 { return page }
        }
        return try XCTUnwrap(last, "the page never settled")
    }

    func close() {
        link?.invalidate()
        link = nil
        navigator.willMove(toParent: nil)
        navigator.view.removeFromSuperview()
        navigator.removeFromParent()
        window.isHidden = true
        window.rootViewController = nil
    }
}

@MainActor
private final class Ticker: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func tick() { action() }
}
#endif
