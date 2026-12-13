// Purpose: Task 0197 — a book is finished when the reader reaches its end, once per
// reading: ~98%, the last page when it starts earlier (short books), the reader's own
// "last screen" signal (single-position EPUBs); never from where the book opened.

import Foundation
import Testing
@testable import Shpindle

@MainActor
@Suite("Reading end detector (task 0197)")
struct ReadingEndDetectorTests {
    private func map(_ fractions: [Double], printLabels: Bool = false) -> ReaderPageMap {
        ReaderPageMap(entries: fractions.enumerated().map { .init(label: "\($0.offset + 1)", fraction: $0.element) },
                      usesPrintLabels: printLabels)
    }

    @Test("Without a page map the end is 98%")
    func defaultThreshold() {
        let detector = ReadingEndDetector()
        #expect(detector.effectiveThreshold == 0.98)
        #expect(!detector.positionChanged(0))
        #expect(!detector.positionChanged(0.97))
        #expect(detector.positionChanged(0.981))
    }

    @Test("A short book's last page starts below 98%: reaching it finishes, not before")
    func shortBookLastPage() {
        let detector = ReadingEndDetector()
        _ = detector.pageMapChanged(ReaderPageMap.positions(fractions: [0, 0.5]), isPDF: false)
        #expect(detector.effectiveThreshold == 0.5)
        #expect(!detector.positionChanged(0))
        #expect(detector.positionChanged(0.5))
    }

    @Test("A long book keeps 98%; print page labels are not an end signal")
    func longBookAndPrintLabels() {
        let detector = ReadingEndDetector()
        _ = detector.pageMapChanged(ReaderPageMap.positions(fractions: stride(from: 0.0, to: 1.0, by: 0.001).map { $0 }), isPDF: false)
        #expect(detector.effectiveThreshold == 0.98)
        let printed = ReadingEndDetector()
        _ = printed.pageMapChanged(map([0, 0.3, 0.6], printLabels: true), isPDF: false)
        #expect(printed.effectiveThreshold == 0.98)
    }

    @Test("A single-position EPUB (production map [0]) finishes on the last-screen signal, not before")
    func singlePositionBook() {
        let detector = ReadingEndDetector()
        // The production map for one position: a single entry at 0.
        #expect(!detector.pageMapChanged(ReaderPageMap.positions(fractions: [0]), isPDF: false))
        // Every location reports the book's start while the screens turn.
        #expect(!detector.positionChanged(0))
        #expect(!detector.positionChanged(0))
        #expect(!detector.positionChanged(nil))
        #expect(detector.endScreenReached())
    }

    @Test("A one-page PDF (production map ends at 1, progression 0) finishes on open")
    func onePagePDF() {
        let detector = ReadingEndDetector()
        _ = detector.pageMapChanged(ReaderPageMap.pdf(totalPages: 1), isPDF: true)
        #expect(detector.positionChanged(0, page: 0))
    }

    @Test("A one-page PDF whose map arrives after its position still finishes")
    func onePagePDFMapLate() {
        let detector = ReadingEndDetector()
        #expect(!detector.positionChanged(0, page: 0))
        #expect(detector.pageMapChanged(ReaderPageMap.pdf(totalPages: 1), isPDF: true))
    }

    @Test("A PDF finishes on its last page, not at 98%")
    func pdfLastPage() {
        let detector = ReadingEndDetector()
        _ = detector.pageMapChanged(ReaderPageMap.pdf(totalPages: 101), isPDF: true)
        #expect(!detector.positionChanged(0, page: 0))
        for page in 1..<100 { #expect(!detector.positionChanged(Double(page) / 100, page: page)) }  // page 100 of 101 is 99%
        #expect(detector.positionChanged(1, page: 100))
    }

    @Test("Resumed on page 99 of a 100-page PDF, a real turn to page 100 finishes")
    func pdfResumeNearEndThenTurn() {
        let detector = ReadingEndDetector()
        _ = detector.pageMapChanged(ReaderPageMap.pdf(totalPages: 100), isPDF: true)
        #expect(!detector.positionChanged(98.0 / 99, page: 98))   // restored; settling
        #expect(!detector.positionChanged(98.0 / 99, page: 98))
        #expect(detector.positionChanged(1, page: 99))
    }

    @Test("Resumed on the last page of a PDF set back to reading: it stays reading")
    func pdfReopenAtEnd() {
        let detector = ReadingEndDetector()
        _ = detector.pageMapChanged(ReaderPageMap.pdf(totalPages: 100), isPDF: true)
        #expect(!detector.positionChanged(1, page: 99))
        #expect(!detector.positionChanged(1, page: 99))
    }

    @Test("Resumed near the end of a long EPUB, one real page turn counts as leaving")
    func epubResumeNearEndThenTurn() {
        let detector = ReadingEndDetector()
        #expect(!detector.positionChanged(0.9745))
        #expect(detector.positionChanged(0.981))
    }

    @Test("An EPUB whose last screen starts before the last position finishes on the screen signal")
    func lastScreenSignal() {
        let detector = ReadingEndDetector()
        #expect(!detector.positionChanged(0))
        #expect(!detector.positionChanged(0.4))       // not the last screen: no signal
        #expect(!detector.positionChanged(0.7))
        #expect(detector.endScreenReached())
    }

    @Test("Finishing happens once; moving back from the end re-arms it")
    func oncePerReading() {
        let detector = ReadingEndDetector()
        #expect(!detector.positionChanged(0))
        #expect(!detector.positionChanged(0.9))
        #expect(detector.positionChanged(0.99))
        #expect(!detector.positionChanged(1))         // same end, further turn: no second finish
        #expect(!detector.endScreenReached())
        #expect(!detector.positionChanged(0.99))      // a relayout at the end: still no
        #expect(!detector.positionChanged(0.6))       // moved away
        #expect(detector.positionChanged(0.99))       // and back: finishes again
    }

    @Test("Reopening on the last page of a book set back to reading does not finish it")
    func reopenAtTheEnd() {
        let byProgress = ReadingEndDetector()
        #expect(!byProgress.positionChanged(0.995))
        #expect(!byProgress.positionChanged(0.995))   // relayout / restore settling
        let byScreen = ReadingEndDetector()
        #expect(!byScreen.positionChanged(0.5))       // short EPUB restored on its last screen
        #expect(!byScreen.endScreenReached())
        #expect(!byScreen.positionChanged(0.5))
        #expect(!byScreen.endScreenReached())
        // Moving away and coming back is reaching the end again.
        #expect(!byScreen.positionChanged(0.1))
        #expect(!byScreen.positionChanged(0.5))
        #expect(byScreen.endScreenReached())
    }

    @Test("Opened mid-book, reaching the end finishes")
    func openedMidBook() {
        let detector = ReadingEndDetector()
        #expect(!detector.positionChanged(0.4))
        #expect(!detector.positionChanged(0.7))
        #expect(detector.positionChanged(0.99))
    }

    @Test("Resumed at 99.7% on a screen before the end: turning to the end screen finishes")
    func resumeAt997ThenEndScreen() {
        let detector = ReadingEndDetector()
        #expect(!detector.positionChanged(0.997))
        #expect(!detector.endScreenChecked(isLast: false))   // the opening screen is not the last
        #expect(!detector.positionChanged(0.997))             // next screen, same position chunk
        #expect(detector.endScreenChecked(isLast: true))
    }

    @Test("Resumed at 99.7%, a forward turn by position finishes")
    func resumeAt997ThenForwardTurn() {
        let detector = ReadingEndDetector()
        #expect(!detector.positionChanged(0.997))
        #expect(detector.positionChanged(0.999))
    }

    @Test("Resumed at 99.7% on the end screen itself: stays reading")
    func resumeAt997OnTheEndScreen() {
        let detector = ReadingEndDetector()
        #expect(!detector.positionChanged(0.997))
        #expect(!detector.endScreenChecked(isLast: true))
        #expect(!detector.endScreenChecked(isLast: true))
    }

    @Test("A page map from another reader cannot lower this book's end threshold (#21)")
    func pageMapFromAnotherReader() {
        let token = UUID()
        let detector = ReadingEndDetector()
        let shortBook = map([0, 0.5])
        for note in [
            Notification(name: .readerPageMapDidChange, object: shortBook, userInfo: ReaderEventSource.userInfo(UUID())),
            Notification(name: .readerPageMapDidChange, object: shortBook, userInfo: nil),
        ] where note.readerToken == token {
            _ = detector.pageMapChanged(note.object as? ReaderPageMap, isPDF: false)
        }
        #expect(detector.effectiveThreshold == ReadingEndDetector.threshold)
    }
}
