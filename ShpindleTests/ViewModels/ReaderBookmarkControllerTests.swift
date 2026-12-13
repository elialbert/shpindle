// Task 0182: the reader's bookmark button — toggle, filled state, late
// answers, ordering, titles, EPUB visibility and the saved text's sync form.
//
// @coordinates-with: ReaderBookmarkController.swift, MockBookmarkStore.swift,
//   ReadiumReaderCoordinator+Bookmarks.swift

import Testing
import Foundation
@testable import Shpindle

/// A page the test moves by hand. `visible` decides which bookmarks are on it;
/// `gate`, when set, holds the next visibility answer until released.
@MainActor
private final class FakePage {
    var target: Locator? = makeEPUBLocator(progression: 0.25)
    var visible: (BookmarkRecord) -> Bool = { _ in false }
    var gate: CheckedContinuation<Void, Never>?
    var holdNext = false
    var probes = 0

    var page: ReaderBookmarkPage {
        ReaderBookmarkPage(
            currentTarget: { [unowned self] in target },
            visibleIds: { [unowned self] records in
                probes += 1
                if holdNext {
                    holdNext = false
                    await withCheckedContinuation { gate = $0 }
                }
                return Set(records.filter(visible).map(\.bookmarkId))
            })
    }

    func release() {
        gate?.resume()
        gate = nil
    }
}

@MainActor
private func makeController(
    store: MockBookmarkStore = MockBookmarkStore()
) -> (ReaderBookmarkController, MockBookmarkStore, NotificationCenter) {
    let center = NotificationCenter()
    let controller = ReaderBookmarkController(
        bookKey: wi9EPUBFingerprint.canonicalKey, store: store, center: center)
    return (controller, store, center)
}

@Suite("ReaderBookmarkController - toggle")
@MainActor
struct ReaderBookmarkControllerToggleTests {

    @Test("a tap on an unmarked page saves a bookmark there, titled, and fills the icon")
    func addsAndFills() async {
        let (controller, store, _) = makeController()
        let page = FakePage()
        controller.titleForLocator = { _ in "Chapter One" }
        controller.attach(page.page)
        await controller.settledForTesting()
        #expect(controller.isPageBookmarked == false)

        let result = await controller.toggle()
        #expect(result == .added)
        #expect(controller.isPageBookmarked)
        let saved = try? await store.fetchBookmarks(forBookWithKey: wi9EPUBFingerprint.canonicalKey)
        #expect(saved?.count == 1)
        #expect(saved?.first?.title == "Chapter One")
        #expect(saved?.first?.locator == page.target)
    }

    @Test("a tap on a filled icon removes every bookmark on the page, and only those")
    func removesThePagesBookmarks() async {
        let store = MockBookmarkStore()
        let key = wi9EPUBFingerprint.canonicalKey
        let here1 = makeBookmarkRecord(locator: makeEPUBLocator(progression: 0.25))
        let here2 = makeBookmarkRecord(locator: makeEPUBLocator(progression: 0.26))
        let elsewhere = makeBookmarkRecord(locator: makeEPUBLocator(progression: 0.8))
        for record in [here1, here2, elsewhere] { await store.seed(record, forBookWithKey: key) }
        let (controller, _, _) = makeController(store: store)
        let page = FakePage()
        page.visible = { ($0.locator.progression ?? 0) < 0.5 }
        controller.attach(page.page)
        await controller.settledForTesting()
        #expect(controller.isPageBookmarked)

        let result = await controller.toggle()
        #expect(result == .removed)
        #expect(controller.isPageBookmarked == false)
        let left = try? await store.fetchBookmarks(forBookWithKey: key)
        #expect(left?.map(\.bookmarkId) == [elsewhere.bookmarkId])
    }

    @Test("the icon follows the page: turn away and back")
    func followsThePage() async {
        let store = MockBookmarkStore()
        await store.seed(makeBookmarkRecord(locator: makeEPUBLocator(progression: 0.25)),
                         forBookWithKey: wi9EPUBFingerprint.canonicalKey)
        let (controller, _, _) = makeController(store: store)
        let page = FakePage()
        var onMarkedPage = true
        page.visible = { _ in onMarkedPage }
        controller.attach(page.page)
        await controller.settledForTesting()
        #expect(controller.isPageBookmarked)

        onMarkedPage = false
        await controller.refresh()
        #expect(controller.isPageBookmarked == false)
        onMarkedPage = true
        await controller.refresh()
        #expect(controller.isPageBookmarked)
    }

    @Test("a late visibility answer from before a tap does not undo the tap")
    func lateProbeDoesNotUndoTap() async {
        let (controller, _, _) = makeController()
        let page = FakePage()
        controller.attach(page.page)
        await controller.settledForTesting()
        // Seed one bookmark elsewhere so refresh asks the page.
        _ = await controller.toggle()
        page.visible = { _ in false }
        await controller.refresh()
        #expect(controller.isPageBookmarked == false)

        // A refresh starts and hangs; the user taps meanwhile.
        page.holdNext = true
        let stale = Task { await controller.refresh() }
        while page.gate == nil { await Task.yield() }
        page.visible = { _ in false }  // the stale answer: "nothing here"
        let tap = await controller.toggle()
        #expect(tap == .added)
        #expect(controller.isPageBookmarked)
        page.release()
        await stale.value
        #expect(controller.isPageBookmarked, "the stale 'nothing here' must be dropped")
    }

    @Test("a tap before the first load lands still removes the page's bookmark")
    func tapBeforeFirstLoad() async {
        let store = MockBookmarkStore()
        await store.seed(makeBookmarkRecord(), forBookWithKey: wi9EPUBFingerprint.canonicalKey)
        let (controller, _, _) = makeController(store: store)
        let page = FakePage()
        page.visible = { _ in true }
        controller.attach(page.page)
        #expect(await controller.toggle() == .removed)
        #expect(await store.addCallCount == 0)
        await controller.settledForTesting()
        #expect(controller.isPageBookmarked == false)
    }

    @Test("a second tap while the first is saving does nothing")
    func reentrantTapIgnored() async {
        let (controller, store, _) = makeController()
        let page = FakePage()
        controller.attach(page.page)
        await controller.settledForTesting()
        _ = await controller.toggle()  // one bookmark, so the next toggle probes
        page.visible = { _ in false }
        page.holdNext = true
        let first = Task { await controller.toggle() }
        while page.gate == nil { await Task.yield() }
        let second = await controller.toggle()
        #expect(second == nil)
        page.release()
        #expect(await first.value == .added)
        #expect(await store.addCallCount == 2)
    }

    @Test("no page attached, or no target yet: the tap does nothing")
    func notReady() async {
        let (controller, store, _) = makeController()
        #expect(await controller.toggle() == nil)
        let page = FakePage()
        page.target = nil
        controller.attach(page.page)
        #expect(await controller.toggle() == nil)
        #expect(await store.addCallCount == 0)
    }

    @Test("detach clears the icon; a stale host's detach is ignored")
    func detach() async {
        let store = MockBookmarkStore()
        await store.seed(makeBookmarkRecord(), forBookWithKey: wi9EPUBFingerprint.canonicalKey)
        let (controller, _, _) = makeController(store: store)
        let old = FakePage()
        old.visible = { _ in true }
        let oldToken = controller.attach(old.page)
        let new = FakePage()
        new.visible = { _ in true }
        let newToken = controller.attach(new.page)
        await controller.settledForTesting()
        #expect(controller.isPageBookmarked)
        controller.detach(oldToken)
        #expect(controller.isPageBookmarked)
        controller.detach(newToken)
        #expect(controller.isPageBookmarked == false)
        #expect(await controller.toggle() == nil)
    }

    @Test("a sync pull that adds a bookmark on this page fills the icon")
    func annotationsChangeReloads() async {
        let store = MockBookmarkStore()
        let (controller, _, center) = makeController(store: store)
        let page = FakePage()
        page.visible = { _ in true }
        controller.attach(page.page)
        await controller.settledForTesting()
        #expect(controller.isPageBookmarked == false)

        await store.seed(makeBookmarkRecord(), forBookWithKey: wi9EPUBFingerprint.canonicalKey)
        center.post(name: .readerAnnotationsDidChange, object: nil)
        for _ in 0..<200 where !controller.isPageBookmarked { await Task.yield() }
        #expect(controller.isPageBookmarked)
        controller.stop()
    }

    @Test("PR187 #1: a page turn while a list reload is reading the store does not drop the new list")
    func pageTurnKeepsPendingReload() async {
        let store = MockBookmarkStore()
        let (controller, _, center) = makeController(store: store)
        let page = FakePage()
        page.visible = { _ in true }
        controller.attach(page.page)
        await controller.settledForTesting()

        await store.seed(makeBookmarkRecord(), forBookWithKey: wi9EPUBFingerprint.canonicalKey)
        await store.holdNextFetchUntilReleased()
        center.post(name: .readerAnnotationsDidChange, object: nil)
        for _ in 0..<500 where !(await store.isFetchHeld) { await Task.yield() }
        #expect(await store.isFetchHeld)
        controller.pageDidChange()
        await Task.yield()
        await store.releaseFetch()
        await controller.settledForTesting()

        #expect(controller.bookmarks.count == 1)
        #expect(controller.isPageBookmarked)
        controller.stop()
    }

    @Test("PR187 #2: a delete the store refuses is not reported as removed and stays listed")
    func failedRemoveIsSurfaced() async {
        let store = MockBookmarkStore()
        let (controller, _, _) = makeController(store: store)
        let kept = makeBookmarkRecord()
        let gone = makeBookmarkRecord()
        await store.seed(kept, forBookWithKey: wi9EPUBFingerprint.canonicalKey)
        await store.seed(gone, forBookWithKey: wi9EPUBFingerprint.canonicalKey)
        await store.failRemove(of: [kept.bookmarkId])
        let page = FakePage()
        page.visible = { _ in true }
        controller.attach(page.page)
        await controller.settledForTesting()

        #expect(await controller.toggle() == .failed)
        #expect(controller.failureMessage != nil)
        #expect(controller.bookmarks.map(\.bookmarkId) == [kept.bookmarkId])
        await controller.settledForTesting()
        #expect(controller.isPageBookmarked, "the refused one is still on the page")
        controller.stop()
    }

    @Test("PR187 #2: a save the store refuses is surfaced and leaves the icon empty")
    func failedAddIsSurfaced() async {
        let store = MockBookmarkStore()
        await store.setAddError(MockBookmarkStoreError.removeRefused)
        let (controller, _, _) = makeController(store: store)
        let page = FakePage()
        controller.attach(page.page)
        await controller.settledForTesting()

        #expect(await controller.toggle() == .failed)
        #expect(controller.failureMessage != nil)
        await controller.settledForTesting()
        #expect(controller.isPageBookmarked == false)
        #expect(controller.bookmarks.isEmpty)
        controller.stop()
    }

    @Test("the reader comes back after it went away: sync pulls reach the icon again")
    func resumeAfterStop() async {
        let store = MockBookmarkStore()
        let (controller, _, center) = makeController(store: store)
        let page = FakePage()
        page.visible = { _ in true }
        controller.attach(page.page)
        await controller.settledForTesting()
        controller.stop()
        controller.resume()
        await controller.settledForTesting()

        await store.seed(makeBookmarkRecord(), forBookWithKey: wi9EPUBFingerprint.canonicalKey)
        center.post(name: .readerAnnotationsDidChange, object: nil)
        for _ in 0..<200 where !controller.isPageBookmarked { await Task.yield() }
        #expect(controller.isPageBookmarked)
        controller.stop()
    }
}

@Suite("ReaderBookmarkController - order and title")
struct ReaderBookmarkOrderTests {
    private let spine = ["intro.xhtml", "ch1.xhtml", "ch2.xhtml"]

    private func epub(_ href: String, _ progression: Double, total: Double? = nil) -> BookmarkRecord {
        makeBookmarkRecord(locator: Locator(
            bookFingerprint: wi9EPUBFingerprint, href: href, progression: progression,
            totalProgression: total, cfi: nil, page: nil, charOffsetUTF16: nil,
            charRangeStartUTF16: nil, charRangeEndUTF16: nil, textQuote: nil,
            textContextBefore: nil, textContextAfter: nil))
    }

    @Test("EPUB: spine order, then progression; a pulled container-relative href sorts with its chapter")
    func epubOrder() {
        let a = epub("ch2.xhtml", 0.1)
        let b = epub("OEBPS/ch1.xhtml", 0.9)  // pulled from another device
        let c = epub("ch1.xhtml", 0.2)
        let d = epub("intro.xhtml", 0.5)
        let sorted = ReaderBookmarkController.sorted([a, b, c, d], spineHrefs: spine)
        #expect(sorted.map(\.bookmarkId) == [d, c, b, a].map(\.bookmarkId))
    }

    @Test("PDF: page order")
    func pdfOrder() throws {
        let pdf = DocumentFingerprint(contentSHA256: String(repeating: "c", count: 64), fileByteCount: 9, format: .pdf)
        let records = try [7, 2, 4].map { page in
            makeBookmarkRecord(locator: try #require(LocatorFactory.pdf(fingerprint: pdf, page: page, totalProgression: nil)))
        }
        let sorted = ReaderBookmarkController.sorted(records, spineHrefs: [])
        #expect(sorted.compactMap(\.locator.page) == [2, 4, 7])
    }

    @Test("title: chapter, else PDF page, else EPUB page label, else nil")
    func titles() throws {
        let toc = [
            TOCEntry(title: "Opening", level: 0, locator: epub("intro.xhtml", 0).locator),
            TOCEntry(title: "The Harbor", level: 0, locator: epub("ch1.xhtml", 0).locator),
        ]
        #expect(ReaderBookmarkController.title(
            for: epub("ch1.xhtml", 0.4).locator, tocEntries: toc, spineHrefs: spine, pageMap: nil) == "The Harbor")

        let pdf = DocumentFingerprint(contentSHA256: String(repeating: "c", count: 64), fileByteCount: 9, format: .pdf)
        let pdfLocator = try #require(LocatorFactory.pdf(fingerprint: pdf, page: 11, totalProgression: nil))
        #expect(ReaderBookmarkController.title(
            for: pdfLocator, tocEntries: [], spineHrefs: [], pageMap: nil) == "Page 12")

        let map = ReaderPageMap.positions(fractions: [0, 0.25, 0.5, 0.75])
        #expect(ReaderBookmarkController.title(
            for: epub("ch2.xhtml", 0.1, total: 0.6).locator, tocEntries: [], spineHrefs: spine,
            pageMap: map) == "Page 3")
        #expect(ReaderBookmarkController.title(
            for: epub("ch2.xhtml", 0.1).locator, tocEntries: [], spineHrefs: spine, pageMap: nil) == nil)
    }
}

@Suite("ReaderBookmarkVisibility")
struct ReaderBookmarkVisibilityTests {
    @Test("chapter match resolves local OPF-relative and pulled container-relative hrefs")
    func inChapter() {
        let order = ["OEBPS/ch1.xhtml", "OEBPS/ch2.xhtml"]
        let local = makeBookmarkRecord(locator: makeEPUBLocator(href: "ch1.xhtml"))
        let pulled = makeBookmarkRecord(locator: makeEPUBLocator(href: "OEBPS/ch1.xhtml"))
        let other = makeBookmarkRecord(locator: makeEPUBLocator(href: "ch2.xhtml"))
        let found = ReaderBookmarkVisibility.inChapter(
            [local, pulled, other], currentHref: "OEBPS/ch1.xhtml", readingOrder: order)
        #expect(found.map(\.bookmarkId) == [local.bookmarkId, pulled.bookmarkId])
    }

    @Test("the text decides when found; otherwise the progression, half open")
    func onPage() {
        let page = 0.25...0.30
        #expect(ReaderBookmarkVisibility.isOnPage(quote: .onPage, progression: 0.9, visible: page))
        #expect(!ReaderBookmarkVisibility.isOnPage(quote: .offPage, progression: 0.26, visible: page))
        #expect(ReaderBookmarkVisibility.isOnPage(quote: .notFound, progression: 0.25, visible: page))
        #expect(ReaderBookmarkVisibility.isOnPage(quote: nil, progression: 0.27, visible: page))
        #expect(!ReaderBookmarkVisibility.isOnPage(quote: nil, progression: 0.30, visible: page),
                "the next page's first line is not on this page")
        #expect(ReaderBookmarkVisibility.isOnPage(quote: nil, progression: 1.0, visible: 0.95...1.0))
        #expect(!ReaderBookmarkVisibility.isOnPage(quote: nil, progression: nil, visible: page))
        #expect(!ReaderBookmarkVisibility.isOnPage(quote: nil, progression: 0.26, visible: nil))
    }

    private func record(_ href: String, _ progression: Double, quote: String? = nil) -> BookmarkRecord {
        makeBookmarkRecord(locator: Shpindle.Locator(
            bookFingerprint: wi9EPUBFingerprint, href: href, progression: progression, totalProgression: nil,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: quote, textContextBefore: nil, textContextAfter: nil))
    }

    @Test("PR187 #6: a fixed-layout spread counts bookmarks in both visible resources, no probe")
    func fixedLayoutSpread() async {
        let left = record("p1.xhtml", 0.0), right = record("p2.xhtml", 0.0, quote: "words"), other = record("p3.xhtml", 0)
        let plan = await ReadiumReaderCoordinator.bookmarkPagePlan(
            [left, right, other], visibleHrefs: ["OEBPS/p1.xhtml", "OEBPS/p2.xhtml"], probedHref: "OEBPS/p1.xhtml",
            readingOrder: ["OEBPS/p1.xhtml", "OEBPS/p2.xhtml", "OEBPS/p3.xhtml"], fixedLayout: true)
        #expect(plan.wholePage == [left.bookmarkId, right.bookmarkId])
        #expect(plan.candidates.isEmpty)
        #expect(plan.probe == nil)
    }

    @Test("PR187 #5/#6: reflowable plan probes only the probed resource's quotes, others by progression")
    func reflowablePlan() async {
        let quoted = record("ch1.xhtml", 0.3, quote: "first words")
        let plain = record("ch1.xhtml", 0.31)
        let nextChapter = record("ch2.xhtml", 0.0, quote: "elsewhere")
        let outside = record("ch3.xhtml", 0.5, quote: "not shown")
        let plan = await ReadiumReaderCoordinator.bookmarkPagePlan(
            [quoted, plain, nextChapter, outside], visibleHrefs: ["ch1.xhtml", "ch2.xhtml"], probedHref: "ch1.xhtml",
            readingOrder: ["ch1.xhtml", "ch2.xhtml", "ch3.xhtml"], fixedLayout: false)
        #expect(plan.wholePage.isEmpty)
        #expect(plan.probe?.count == 1)
        #expect(plan.probe?.script.contains("first words") == true)
        let byId = Dictionary(uniqueKeysWithValues: plan.candidates.map { ($0.id, $0) })
        #expect(byId[quoted.bookmarkId]?.quoteIndex == 0)
        #expect(byId[plain.bookmarkId]?.quoteIndex == nil)
        #expect(byId[nextChapter.bookmarkId]?.quoteIndex == nil)
        #expect(byId[nextChapter.bookmarkId]?.href == "ch2.xhtml")
        #expect(byId[outside.bookmarkId] == nil)
    }

    @Test("probe script carries bounded quotes; replies parse, a wrong count is rejected")
    func probeScript() throws {
        let long = String(repeating: "x", count: 500)
        let script = try #require(ReadiumReaderCoordinator.bookmarkProbeScript([
            .init(quote: long, before: long, progression: 0.5), .init(quote: "a \"quoted\" line", before: nil),
        ]))
        #expect(script.contains("\"p\":0.5"))
        #expect(!script.contains(String(repeating: "x", count: ReadiumReaderCoordinator.bookmarkQuoteLength + 1)))
        #expect(script.contains("\\\"quoted\\\""))
        let reply = #"[{"v":"on","p":0.25},{"v":"off","p":0.5},{"v":"none"},{"v":"off","p":7}]"#
        #expect(ReadiumReaderCoordinator.parseBookmarkProbe(reply, count: 4) == [
            .init(visibility: .onPage, pageProgression: 0.25),
            .init(visibility: .offPage, pageProgression: 0.5),
            .init(visibility: .notFound, pageProgression: nil),
            .init(visibility: .offPage, pageProgression: nil),  // out of range: dropped
        ])
        #expect(ReadiumReaderCoordinator.parseBookmarkProbe(#"[{"v":"on"}]"#, count: 2) == nil)
        #expect(ReadiumReaderCoordinator.parseBookmarkProbe("nope", count: 1) == nil)
    }

    @Test("a bookmark's saved text survives the sync wire form (booksync §6)")
    func syncRoundTrip() throws {
        let locator = Locator(
            bookFingerprint: wi9EPUBFingerprint, href: "ch1.xhtml", progression: 0.25,
            totalProgression: 0.4, cfi: nil, page: nil, charOffsetUTF16: nil,
            charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: "The keeper climbed", textContextBefore: "at dusk. ", textContextAfter: nil)
        let wire = try #require(ShpindexAnnotationLocator.encode(locator, quote: nil, opfDirectory: "OEBPS"))
        let back = try #require(ShpindexAnnotationLocator.decode(wire, fingerprint: wi9EPUBFingerprint))
        #expect(back.href == "OEBPS/ch1.xhtml")
        #expect(back.progression == 0.25)
        #expect(back.totalProgression == 0.4)
        #expect(back.textQuote == "The keeper climbed")
        #expect(back.textContextBefore == "at dusk. ")
    }
}
