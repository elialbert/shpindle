// Purpose: Task 0062 — one tap for each completed page turn when the setting is
// on; none for abandoned, refused or programmatic moves, or when it is off.
//
// @coordinates-with PageTurnHaptic.swift, PageTurnDriver.swift

import Testing
import UIKit
@testable import Shpindle

@Suite("Page turn haptic")
@MainActor
struct PageTurnHapticTests {

    private final class Sink: PageTurnHapticSink {
        var prepares = 0
        var taps = 0
        func prepare() { prepares += 1 }
        func tap() { taps += 1 }
    }

    /// Fake navigator: two chapters across pages 0...10.
    private final class Book {
        var page = 5
        var chapter: Int { page / 6 }
        func turn(_ forward: Bool) -> Bool {
            let next = page + (forward ? 1 : -1)
            guard (0...10).contains(next) else { return false }
            page = next
            return true
        }
    }

    private let host = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
    private let book = Book()
    private let sink = Sink()
    private let suiteName = "PageTurnHapticTests.\(UUID().uuidString)"

    private let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    private func makeStore(enabled: Bool = true) -> ReaderSettingsStore {
        let store = ReaderSettingsStore(defaults: defaults)
        store.hapticOnPageTurn = enabled
        defaults.removePersistentDomain(forName: suiteName)
        return store
    }

    private func makeDriver(enabled: Bool = true, store: ReaderSettingsStore? = nil) -> PageTurnDriver {
        host.addSubview(UIView(frame: host.bounds))
        return PageTurnDriver(
            host: host,
            turnPage: { [book] forward in
                await Task.yield()
                return book.turn(forward)
            },
            isRightToLeft: { false },
            reduceMotion: { false },
            awaitPaint: { await Task.yield() },
            haptic: PageTurnHaptic(settingsStore: store ?? makeStore(enabled: enabled), sink: sink, schedule: { $0() })
        )
    }

    /// Lets every queued turn land and ends the animation on screen.
    private func settle(_ driver: PageTurnDriver) async {
        await driver.waitUntilIdle()
        driver.finishCurrent()
        await driver.waitUntilIdle()
    }

    @Test(arguments: [PageTurnAnimator.Direction.forward, .backward])
    func tapTurnFiresOnce(direction: PageTurnAnimator.Direction) async {
        book.page = 3
        let driver = makeDriver()
        driver.turn(direction)
        #expect(sink.prepares == 1)
        #expect(sink.taps == 0)
        await settle(driver)
        driver.finishCurrent()
        #expect(sink.taps == 1)
    }

    @Test func chapterBoundaryFiresOnce() async {
        let driver = makeDriver()
        let chapter = book.chapter
        driver.turn(.forward)
        await settle(driver)
        #expect(book.chapter == chapter + 1)
        #expect(sink.taps == 1)
    }

    @Test func liveSettingAppliesToTheNextCompletedTurn() async {
        let store = makeStore(enabled: false)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let driver = makeDriver(store: store)
        driver.turn(.forward)
        await settle(driver)
        #expect(sink.taps == 0)

        store.hapticOnPageTurn = true
        driver.turn(.forward)
        await settle(driver)
        #expect(sink.taps == 1)
        #expect(sink.prepares == 1)

        store.hapticOnPageTurn = false
        driver.turn(.forward)
        await settle(driver)
        #expect(sink.taps == 1)
        #expect(sink.prepares == 1)
        #expect(book.page == 8)
    }

    @Test func rapidTurnsFireOnceEach() async {
        let driver = makeDriver()
        for _ in 0..<4 { driver.turn(.forward) }
        await settle(driver)
        #expect(sink.taps == 4)
    }

    @Test(arguments: [true, false])
    func committedDragFiresOnce(releasedBeforePageWasReady: Bool) async {
        book.page = 2
        let driver = makeDriver()
        driver.beginDrag(.forward)
        if !releasedBeforePageWasReady {
            await driver.waitUntilIdle()
            #expect(sink.taps == 0, "finger still down")
        }
        driver.endDrag(commit: true)
        await settle(driver)
        #expect(book.page == 3)
        #expect(sink.taps == 1)
    }

    @Test(arguments: [true, false])
    func dragOvertakenByATapCountsAsTurned(pageWasReady: Bool) async {
        let driver = makeDriver()
        driver.beginDrag(.forward)
        if pageWasReady { await driver.waitUntilIdle() }
        driver.turn(.forward)
        await settle(driver)
        #expect(book.page == 7)
        #expect(sink.taps == 2)
    }

    @Test(arguments: [true, false])
    func cancelledDragDoesNotFire(releasedBeforePageWasReady: Bool) async {
        let driver = makeDriver()
        driver.beginDrag(.forward)
        if !releasedBeforePageWasReady { await driver.waitUntilIdle() }
        driver.endDrag(commit: false)
        await settle(driver)
        #expect(book.page == 5)
        #expect(sink.taps == 0)
    }

    @Test(arguments: [true, false])
    func bounceAtTheLastPageDoesNotFire(isDrag: Bool) async {
        book.page = 10
        let driver = makeDriver()
        if isDrag {
            driver.beginDrag(.forward)
            driver.endDrag(commit: true)
        } else {
            driver.turn(.forward)
        }
        await settle(driver)
        #expect(sink.taps == 0)
    }

    @Test func jumpDoesNotFire() async {
        let driver = makeDriver()
        await driver.jump { [book] in book.page = 0 }
        await settle(driver)
        #expect(sink.taps == 0)
        #expect(sink.prepares == 0)
    }

    @Test func turnVoidedByAJumpDoesNotFire() async {
        let driver = makeDriver()
        driver.turn(.forward)
        await driver.jump { [book] in book.page = 0 }
        await settle(driver)
        #expect(sink.taps == 0)
    }

    @Test func settingOffNeverTouchesTheGenerator() async {
        let driver = makeDriver(enabled: false)
        driver.turn(.forward)
        driver.beginDrag(.forward)
        driver.endDrag(commit: true)
        await settle(driver)
        #expect(book.page == 7)
        #expect(sink.taps == 0)
        #expect(sink.prepares == 0)
    }

    // MARK: - Page-indexed readers (PDF)

    @Test(arguments: [true, false])
    func indexedTurnsFireOnlyWhenThePageChanges(enabled: Bool) {
        let navigator = PDFPageNavigator()
        navigator.totalPages = 2
        let haptic = PageTurnHaptic(sink: sink, schedule: { $0() })
        haptic.turn(navigator, enabled: enabled) { $0.previousPage() }  // already first
        haptic.turn(navigator, enabled: enabled) { $0.nextPage() }
        haptic.turn(navigator, enabled: enabled) { $0.nextPage() }  // already last
        #expect(sink.taps == (enabled ? 1 : 0))
    }

    @Test func restoresAndJumpsOnAnIndexedReaderDoNotFire() {
        let navigator = PDFPageNavigator()
        navigator.totalPages = 10
        navigator.syncCurrentPage(4)
        navigator.jumpToPage(7)
        #expect(sink.taps == 0)
    }

    // MARK: - Setting

    @Test func settingDefaultsOffAndRoundTrips() throws {
        let name = "PageTurnHapticTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = ReaderSettingsStore(defaults: defaults)
        #expect(!store.hapticOnPageTurn)
        store.hapticOnPageTurn = true
        #expect(ReaderSettingsStore(defaults: defaults).hapticOnPageTurn)
        store.hapticOnPageTurn = false
        #expect(!ReaderSettingsStore(defaults: defaults).hapticOnPageTurn)
    }
}
