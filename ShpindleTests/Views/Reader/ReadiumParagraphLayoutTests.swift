// Task 0251: paragraph indents, the book's own section gaps, and no blank page
// after a chapter's last line. Runs a real Readium navigator and coordinator
// on a book marked up like the one the task quotes.

#if canImport(UIKit)
import XCTest
import UIKit
import WebKit
import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

@MainActor
final class ReadiumParagraphLayoutTests: XCTestCase {

    private let portrait = CGSize(width: 402, height: 754)
    private let landscape = CGSize(width: 750, height: 340)

    // MARK: - Blank page at the chapter end

    /// The chapter grows a line at a time, so its last line falls everywhere
    /// on the page, the very bottom included. The last page always has text.
    /// Several page heights: the space left under a full page differs.
    func testLastLineAtThePageBottomAddsNoBlankPage() async throws {
        try await assertNoBlankLastPage(Self.novelEnd, heights: [754, 744, 734])
    }

    func testNoBlankLastPageAtOtherFontSizesAndLineSpacings() async throws {
        for (font, spacing) in [(12.0, 1.2), (12.0, 2.0), (44.0, 1.5)] {
            try await assertNoBlankLastPage(Self.spacedEnd, fontSize: font, lineSpacing: spacing)
        }
    }

    func testNoBlankLastPageInLandscape() async throws {
        try await assertNoBlankLastPage(Self.novelEnd, size: landscape)
    }

    /// Wrappers with their own bottom margin and padding, a forced break, and
    /// empty elements after the text, breaks inside them included.
    func testTrailingWrappersAndSpacersAddNoBlankPage() async throws {
        try await assertNoBlankLastPage("""
            <div class="wrap"><blockquote><p class="indented" id="last">The end.</p></blockquote></div>
            <p class="flush_left"></p><div class="wrap"><p class="spaced"></p><div class="wrap"></div></div>
            """)
    }

    /// Whatever follows the text keeps its size: ornaments drawn by CSS, notes,
    /// pictures, lines and heights the book asked for.
    func testWhatFollowsTheTextKeepsItsSize() async throws {
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"40\"></svg>"
        let endings = [
            "<div id=\"x\" style=\"background-image:linear-gradient(red,blue);padding:12px\">&#160;</div>": 24.0,
            "<div id=\"x\" style=\"border-top:1px solid\">&#160;</div>": 15,
            "<div id=\"x\" class=\"fleuron\">&#160;</div>": 15,
            "<div id=\"x\"><p class=\"fleuron\"><br/></p></div>": 15,
            "<div id=\"x\" style=\"height:30px\">&#160;</div>": 30,
            "<p id=\"x\" class=\"flush_left\">&#160;</p>": 15,
            "<aside id=\"x\" hidden=\"hidden\" style=\"display:block\">1. A note.<br/>Line two.</aside>": 30,
            "<aside id=\"x\" hidden=\"hidden\" style=\"display:block\">&#160;\(svg)</aside>": 40,
            // Transparent in Readium's opaque themes, but seen over a photo background.
            "<div id=\"x\" style=\"padding:12px;background:#888\"></div>": 24,
            "<div id=\"x\" class=\"swatch\"></div>": 24,
        ]
        for (ending, least) in endings {
            let host = try await Host(chapter: Self.novelEnd + ending + "<div class=\"wrap\"></div>", size: portrait)
            defer { host.close() }
            let height = try await host.height("x")
            XCTAssertGreaterThanOrEqual(height, least, ending)
        }
    }

    /// An ornament ends the chapter, so the text above it keeps the space between.
    func testTextKeepsItsSpaceAboveATrailingOrnament() async throws {
        let host = try await Host(
            chapter: Self.novelEnd + "<div id=\"x\" class=\"fleuron\">&#160;</div>", size: portrait)
        defer { host.close() }
        let em = try await host.style("last", "fontSize")
        let gap = try await host.gap("last", "x")
        XCTAssertEqual(gap, em, accuracy: 0.5)
    }

    /// Text the book hides with a class does not end the chapter.
    func testHiddenTextAfterTheEndAddsNoBlankPage() async throws {
        try await assertNoBlankLastPage(Self.novelEnd + "<p class=\"gone\">Hidden.</p>")
    }

    /// Vertical text is left alone.
    func testVerticalChapterEndIsLeftAlone() async throws {
        let host = try await Host(
            chapter: "<p>One.</p><p id=\"last\" class=\"closing\">Two.</p>", size: portrait,
            css: Host.novelCSS + "html,body{writing-mode:vertical-rl !important}")
        defer { host.close() }
        let marks = try await host.numbers("[document.querySelectorAll('[data-shpindle-end]').length]")
        XCTAssertEqual(marks, [0])
    }

    /// A picture box whose height is all bottom padding keeps it.
    func testTrailingAspectRatioBoxKeepsItsHeight() async throws {
        let host = try await Host(chapter: """
            <p class="indented">Before.</p><div id="outer" style="padding-bottom:20px">\
            <div id="box" style="position:relative;height:0;padding-bottom:50%">\
            <svg style="position:absolute;top:0;left:0;width:100%;height:100%" xmlns="http://www.w3.org/2000/svg">\
            <rect width="50" height="50"/></svg></div></div>
            """, size: portrait)
        defer { host.close() }
        let box = try await host.height("box")
        let outer = try await host.height("outer")
        XCTAssertGreaterThan(box, 100)
        XCTAssertEqual(outer, box, accuracy: 0.5, "the wrapper's own padding is dropped")
    }

    /// Neither script is installed for fixed-layout books.
    func testFixedLayoutBookGetsNeitherScript() async throws {
        let fixed = try await Host.installedScripts(fixedLayout: true)
        let reflowable = try await Host.installedScripts(fixedLayout: false)
        let ours = [ReadiumReaderCoordinator.paragraphGapJS, ReadiumReaderCoordinator.chapterEndJS]
        XCTAssertEqual(reflowable.filter(ours.contains), ours, "gap first: the other removes a margin it reads")
        XCTAssertEqual(fixed.filter(ours.contains), [])
        XCTAssertFalse(fixed.isEmpty)
    }

    /// A place saved on the old blank page (its anchor is the chapter's trailing
    /// whitespace, which draws nothing) reopens on the last page of text.
    func testPlaceSavedOnTheOldBlankPageOpensOnTheLastPage() async throws {
        let line = "<p class=\"indented\">x</p>"
        let anchor = try XCTUnwrap(ContentAnchor(offset: 1_000_000, length: 1_000_001, prefix: "", suffix: ""))
        let saved = anchor.attached(to: ReadiumShared.Locator(
            href: try XCTUnwrap(AnyURL(string: "c1.xhtml")), mediaType: .xhtml,
            locations: .init(progression: 18.0 / 19.0)))
        let host = try await Host(
            chapter: String(repeating: line, count: 538) + Self.novelEnd, size: portrait, initialLocation: saved)
        defer { host.close() }
        let page = try await host.numbers("""
            (()=>{const r=document.getElementById('last').getBoundingClientRect(), w=window.innerWidth;
            return [Math.round(window.scrollX/w)+1,Math.round(document.scrollingElement.scrollWidth/w),r.left>=0&&r.left<w?1:0]})()
            """)
        XCTAssertGreaterThan(page[1], 10)
        XCTAssertEqual(page[0], page[1], "opens on the last page")
        XCTAssertEqual(page[2], 1, "with the last line on it")
    }

    /// A picture that ends a chapter is content: it stays whole.
    func testTrailingPictureStaysVisible() async throws {
        let host = try await Host(chapter: """
            <p class="indented">Before.</p><p class="flush_left"><svg id="last" xmlns="http://www.w3.org/2000/svg" \
            width="120" height="90"><rect width="120" height="90"/></svg></p>
            """, size: portrait)
        defer { host.close() }
        let box = try await host.numbers("""
            (()=>{const r=document.getElementById('last').getBoundingClientRect();return [r.width,r.height]})()
            """)
        XCTAssertEqual(box, [120, 90])
    }

    // MARK: - Indents and gaps

    func testBookIndentsAndSectionGapsShow() async throws {
        let host = try await Host(chapter: """
            <p class="flush_left_nsb" id="first">First.</p><p class="indented" id="a">One.</p>
            <p class="indented" id="b">Two.</p><p class="flush_left" id="scene">Elsewhere.</p>
            <p class="indented" id="c">Three.</p>
            """, size: portrait)
        defer { host.close() }
        let em = try await host.style("a", "fontSize")
        let first = try await host.style("first", "textIndent")
        let a = try await host.style("a", "textIndent")
        let scene = try await host.style("scene", "textIndent")
        XCTAssertEqual(first, 0)
        XCTAssertEqual(a, 1.2 * em, accuracy: 0.5)
        XCTAssertEqual(scene, 0)
        let ordinary = try await host.gap("a", "b")
        let section = try await host.gap("b", "scene")
        XCTAssertEqual(ordinary, 0, accuracy: 0.5)
        XCTAssertEqual(section, em, accuracy: 0.5)
    }

    /// Block paragraphs: the book's margins, no indent added.
    func testMarginSpacedBookKeepsItsMargins() async throws {
        let host = try await Host(chapter: """
            <p class="spaced" id="a">One.</p><p class="spaced" id="b">Two.</p><p class="spaced">Three.</p>
            """, size: portrait)
        defer { host.close() }
        let em = try await host.style("a", "fontSize")
        let indent = try await host.style("b", "textIndent")
        let gap = try await host.gap("a", "b")
        XCTAssertEqual(indent, 0)
        XCTAssertEqual(gap, em, accuracy: 0.5)
    }

    /// The space may all be below each paragraph, the chapter's last one included.
    func testBookSpacedBelowItsParagraphsGetsNoFallbackGap() async throws {
        let host = try await Host(chapter: """
            <p class="below" id="a">One.</p><p class="below" id="b">Two.</p>
            """, size: portrait)
        defer { host.close() }
        let em = try await host.style("a", "fontSize")
        let gap = try await host.gap("a", "b")
        XCTAssertEqual(gap, 0.25 * em, accuracy: 0.5)
    }

    /// The last paragraph's own bottom margin separates it from nothing.
    func testBottomMarginOnTheLastParagraphIsNoCue() async throws {
        let host = try await Host(chapter: """
            <p class="flush_left_nsb" id="a">One.</p>
            <p class="flush_left_nsb" id="b" style="margin-bottom:1em">Two.</p>
            """, size: portrait)
        defer { host.close() }
        let em = try await host.style("a", "fontSize")
        let gap = try await host.gap("a", "b")
        XCTAssertEqual(gap, ReadiumReaderCoordinator.paragraphFallbackGap * em, accuracy: 0.5)
    }

    /// Every paragraph of a long chapter with no cue is measured: a break set by
    /// an id, with the same classes as its neighbours, keeps its own space.
    func testLongChapterWithNoCueKeepsBreaksSetByID() async throws {
        let host = try await Host(chapter: Self.lines("flush_left_nsb", 400) + """
            <p class="flush_left_nsb" id="a">One.</p><p class="flush_left_nsb" id="b">Two.</p>
            <p class="flush_left_nsb" id="scene">Elsewhere.</p><p class="flush_left_nsb">Three.</p>
            """, size: portrait, css: Host.novelCSS + "#scene{margin-top:2em}")
        defer { host.close() }
        let em = try await host.style("a", "fontSize")
        let ordinary = try await host.gap("a", "b")
        let section = try await host.gap("b", "scene")
        XCTAssertEqual(ordinary, ReadiumReaderCoordinator.paragraphFallbackGap * em, accuracy: 0.5)
        XCTAssertEqual(section, 2 * em, accuracy: 0.5)
    }

    /// The whole chapter decides, not how it starts: a long plain opening in an
    /// indented chapter gets no gap, and few of its paragraphs are measured.
    func testLongIndentedChapterWithAPlainOpeningGetsNoGap() async throws {
        let host = try await Host(
            chapter: "<p class=\"flush_left_nsb\" id=\"a\">One.</p><p class=\"flush_left_nsb\" id=\"b\">Two.</p>"
                + Self.lines("flush_left_nsb", 100) + Self.lines("indented", 300), size: portrait)
        defer { host.close() }
        let gap = try await host.gap("a", "b")
        XCTAssertEqual(gap, 0, accuracy: 0.5)
        let measured = try await host.numbers("""
            (()=>{const real=window.getComputedStyle;let count=0;
            window.getComputedStyle=function(){count++;return real.apply(window,arguments)};
            try{\(ReadiumReaderCoordinator.paragraphGapJS)}finally{window.getComputedStyle=real}
            return [count]})()
            """)[0]
        XCTAssertGreaterThan(measured, 0)
        XCTAssertLessThanOrEqual(measured, 120)
    }

    /// No indent and no margins: a small gap, and a section break stays larger.
    func testBookWithNoParagraphCueGetsASmallGap() async throws {
        let host = try await Host(chapter: """
            <h2>Part</h2><p class="flush_left_nsb" id="first">First.</p><p class="flush_left_nsb" id="a">One.</p>
            <p class="flush_left_nsb" id="b">Two.</p><p class="flush_left" id="scene">Elsewhere.</p>
            <p class="flush_left_nsb">Three.</p>
            """, size: portrait)
        defer { host.close() }
        let em = try await host.style("a", "fontSize")
        let ordinary = try await host.gap("a", "b")
        let section = try await host.gap("b", "scene")
        XCTAssertEqual(ordinary, ReadiumReaderCoordinator.paragraphFallbackGap * em, accuracy: 0.5)
        XCTAssertEqual(section, em, accuracy: 0.5)
    }

    /// No stylesheet at all: Readium's default sheet indents, so no gap.
    func testBookWithoutAStylesheetGetsReadiumsIndents() async throws {
        let host = try await Host(
            chapter: "<h2>Part</h2><p id=\"first\">First.</p><p id=\"a\">One.</p><p id=\"b\">Two.</p>",
            size: portrait, css: nil)
        defer { host.close() }
        let first = try await host.style("first", "textIndent")
        let a = try await host.style("a", "textIndent")
        let gap = try await host.gap("a", "b")
        XCTAssertEqual(first, 0)
        XCTAssertGreaterThan(a, 0)
        XCTAssertEqual(gap, 0, accuracy: 0.5)
    }

    /// Chinese, Japanese and Korean books keep their own paragraph treatment.
    func testCJKBookGetsNoFallbackGap() async throws {
        let host = try await Host(chapter: """
            <p class="flush_left_nsb" id="a">一。</p><p class="flush_left_nsb" id="b">二。</p>
            """, size: portrait, language: "zh")
        defer { host.close() }
        let gap = try await host.gap("a", "b")
        XCTAssertEqual(gap, 0, accuracy: 0.5)
    }

    // MARK: - Helpers

    /// On the line grid up to the last line, which can then end exactly at the
    /// page bottom with its margin left over.
    private static let novelEnd =
        "<p class=\"indented\">Nearly there.</p>\n<p class=\"closing\" id=\"last\">\u{2018}The end.\u{2019}</p>"

    private static func lines(_ style: String, _ count: Int) -> String {
        String(repeating: "<p class=\"\(style)\">x</p>", count: count)
    }

    /// The last paragraph carries the book's own bottom margin.
    private static let spacedEnd =
        "<p class=\"spaced\">Nearly there.</p>\n<p class=\"spaced\" id=\"last\">\u{2018}The end.\u{2019}</p>"

    private func assertNoBlankLastPage(
        _ end: String, size: CGSize? = nil, heights: [CGFloat] = [], fontSize: CGFloat = 18, lineSpacing: CGFloat = 1.5,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for height in heights {
            try await assertNoBlankLastPage(
                end, size: CGSize(width: portrait.width, height: height), fontSize: fontSize,
                lineSpacing: lineSpacing, file: file, line: line)
        }
        guard heights.isEmpty else { return }
        let host = try await Host(
            chapter: "<p class=\"flush_left_nsb\" id=\"first\">Start.</p>" + end, size: size ?? portrait,
            fontSize: fontSize, lineSpacing: lineSpacing)
        defer { host.close() }
        // [lines added, columns, column of the last text, points left below it], one per length.
        let rows = try await host.numbers("""
            (()=>{
              const virtual=document.getElementById('readium-virtual-page');if(virtual)virtual.remove();
              const root=document.scrollingElement;
              const per=parseInt(getComputedStyle(document.documentElement).columnCount)||1;
              const width=window.innerWidth/per, out=[], first=document.getElementById('first');
              for(let n=0;n<70;n++){
                const p=document.createElement('p');p.className='indented';p.textContent='x';
                first.after(p);
                const range=document.createRange();range.selectNodeContents(document.getElementById('last'));
                const r=[...range.getClientRects()].pop();
                out.push(n+1,Math.round(root.scrollWidth/width),
                  Math.floor((r.left+window.scrollX)/width)+1,window.innerHeight-r.bottom);
              }
              return out;})()
            """)
        let lengths = stride(from: 0, to: rows.count, by: 4).map { Array(rows[$0..<$0 + 4]) }
        XCTAssertEqual(lengths.count, 70, file: file, line: line)
        XCTAssertGreaterThan(Set(lengths.map { $0[2] }).count, 1, "never crossed a page", file: file, line: line)
        // Two columns to a page: an odd last column leaves half a page, not a blank one.
        let blank = lengths.filter { $0[1] > $0[2] }
        XCTAssertEqual(
            blank, [], "font \(fontSize), spacing \(lineSpacing): blank column after the text", file: file, line: line)
    }
}

/// One open of a one-chapter book, wired as `ReadiumNavigatorRepresentable` wires it.
@MainActor
private final class Host {
    /// The task's book: every break is a class, no `<br/>`.
    static let novelCSS = """
        p.indented{margin:0;text-indent:1.2em}
        p.flush_left{margin:1em 0 0 0;text-indent:0}
        p.flush_left_nsb{margin:0;text-indent:0}
        p.closing{margin:0 0 1em 0;text-indent:1.2em}
        p.spaced{margin:1em 0;text-indent:0}
        p.below{margin:0 0 0.25em 0;text-indent:0}
        .fleuron::before{content:"\\2766"}
        .swatch{padding:12px;background:#888}
        .gone{display:none}
        div.wrap{margin-bottom:2em;padding-bottom:1em;break-after:page}
        """

    private let window: UIWindow
    private let navigator: EPUBNavigatorViewController
    private let coordinator: ReadiumReaderCoordinator
    private let url: URL
    private let suite = "paragraphs-\(UUID().uuidString)"

    init(
        chapter: String, size: CGSize, fontSize: CGFloat = 18, lineSpacing: CGFloat = 1.5,
        css: String? = Host.novelCSS, language: String = "en",
        initialLocation: ReadiumShared.Locator? = nil
    ) async throws {
        url = try Self.book(chapter: chapter, css: css, language: language)
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case let .ready(publication) = viewModel.state else { throw CocoaError(.fileReadCorruptFile) }
        coordinator = ReadiumReaderCoordinator(
            fingerprintKey: "task0251", readerToken: UUID(), onLocationChange: { _ in },
            highlightAdapter: ReadiumDecorationHighlightAdapter())
        let preferences = ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .paper, typography: TypographySettings(fontSize: fontSize, lineSpacing: lineSpacing),
            calibratedFontSizePt: fontSize,
            isCJKContent: ReadiumEPUBReaderViewModel.isCJKLanguage(publication.metadata.languages.first))
        navigator = try EPUBNavigatorViewController(
            publication: publication, initialLocation: initialLocation,
            config: .init(
                preferences: preferences, editingActions: [],
                fontFamilyDeclarations: ReadiumEPUBReaderViewModel.bundledFontFamilyDeclarations()))
        navigator.delegate = coordinator
        coordinator.lineFitDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        coordinator.lastFitPreferences = preferences
        coordinator.typographySignature = ReaderLineFitMemory.signature(of: preferences)
        coordinator.attach(navigator: navigator, restoring: initialLocation)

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
        try await settle()
    }

    /// Until the chapter is loaded, fitted to whole lines, and its height holds still.
    private func settle() async throws {
        var last: [Double] = []
        var stable = 0
        for _ in 0..<240 {
            try await Task.sleep(nanoseconds: 100_000_000)
            guard coordinator.lastRenderedHref != nil, let now = try? await numbers("""
                document.readyState==='complete'&&document.querySelector('p')\
                ?[window.innerHeight,document.scrollingElement.scrollWidth]:null
                """) else { continue }
            stable = now == last ? stable + 1 : 0
            last = now
            if stable >= 8 { return }
        }
        XCTFail("the chapter never settled")
    }

    func numbers(_ script: String) async throws -> [Double] {
        let result = await navigator.evaluateJavaScript(script)
        guard case let .success(value) = result, let numbers = value as? [NSNumber] else {
            throw CocoaError(.coderReadCorrupt, userInfo: [NSDebugDescriptionErrorKey: "\(result)"])
        }
        return numbers.map(\.doubleValue)
    }

    func style(_ id: String, _ property: String) async throws -> Double {
        try await numbers("[parseFloat(getComputedStyle(document.getElementById('\(id)')).\(property))]")[0]
    }

    func height(_ id: String) async throws -> Double {
        try await numbers("[document.getElementById('\(id)').getBoundingClientRect().height]")[0]
    }

    /// The scripts the coordinator installs for a book, in order.
    static func installedScripts(fixedLayout: Bool) async throws -> [String] {
        let url = try book(chapter: "<p>One.</p>", css: nil, language: "en", fixedLayout: fixedLayout)
        defer { try? FileManager.default.removeItem(at: url) }
        let viewModel = ReadiumEPUBReaderViewModel(fileURL: url)
        await viewModel.open()
        guard case let .ready(publication) = viewModel.state else { throw CocoaError(.fileReadCorruptFile) }
        let coordinator = ReadiumReaderCoordinator(
            fingerprintKey: "task0251", readerToken: UUID(), onLocationChange: { _ in },
            highlightAdapter: ReadiumDecorationHighlightAdapter())
        let navigator = try EPUBNavigatorViewController(publication: publication, initialLocation: nil)
        let controller = WKUserContentController()
        coordinator.navigator(navigator, setupUserScripts: controller)
        return controller.userScripts.map(\.source)
    }

    /// The space between two paragraphs' boxes.
    func gap(_ above: String, _ below: String) async throws -> Double {
        try await numbers("""
            [document.getElementById('\(below)').getBoundingClientRect().top\
            -document.getElementById('\(above)').getBoundingClientRect().bottom]
            """)[0]
    }

    func close() {
        coordinator.detach()
        navigator.willMove(toParent: nil)
        navigator.view.removeFromSuperview()
        navigator.removeFromParent()
        window.isHidden = true
        window.rootViewController = nil
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: url)
    }

    private static func book(chapter: String, css: String?, language: String, fixedLayout: Bool = false) throws -> URL {
        let link = css == nil ? "" : "<link rel=\"stylesheet\" type=\"text/css\" href=\"book.css\"/>"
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
                <dc:identifier id="id">task0251-paragraphs</dc:identifier>
                <dc:title>Paragraphs</dc:title><dc:language>\(language)</dc:language>
                \(fixedLayout ? "<meta property=\"rendition:layout\">pre-paginated</meta>" : "")
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                \(css == nil ? "" : "<item id=\"css\" href=\"book.css\" media-type=\"text/css\"/>")
                <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine><itemref idref="c1"/></spine>
            </package>
            """.utf8)),
            .init(name: "nav.xhtml", data: Data("""
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
              <head><title>Nav</title></head>
              <body><nav epub:type="toc"><ol><li><a href="c1.xhtml">One</a></li></ol></nav></body>
            </html>
            """.utf8)),
            .init(name: "c1.xhtml", data: Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>One</title>\(link)</head>
            <body><section>\(chapter)</section>
            </body></html>
            """.utf8)),
        ]
        if let css { entries.append(.init(name: "book.css", data: Data(css.utf8))) }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("task0251-\(UUID().uuidString).epub")
        try ZIPWriter.createArchive(entries: entries).write(to: url)
        return url
    }
}
#endif
