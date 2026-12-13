// Purpose: Task 0180 review round 2 (#12, #21, #17) — the reader events the
// session tracking listens to say which reader posted them, and a PDF says
// where it opened only once the saved page is placed.

import Foundation
import Testing
@testable import Shpindle

@MainActor
@Suite("Reader event provenance (task 0180 review 2)")
struct ReaderEventSourceTests {
    private let fingerprint = DocumentFingerprint(
        contentSHA256: String(repeating: "a", count: 64), fileByteCount: 4096, format: .pdf)

    private func locator(page: Int) -> Shpindle.Locator {
        Shpindle.Locator(bookFingerprint: fingerprint, href: nil, progression: nil, totalProgression: 0.5, cfi: nil,
                         page: page, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                         textQuote: nil, textContextBefore: nil, textContextAfter: nil)
    }

    @Test("A Readium position carries its reader's token; an untagged one carries none (#12)")
    func readiumPositionTagged() {
        let center = NotificationCenter()
        var received: [UUID?] = []
        let observer = center.addObserver(forName: .readerPositionDidChange, object: nil, queue: nil) {
            received.append($0.readerToken)
        }
        defer { center.removeObserver(observer) }
        let token = UUID()
        ReadiumPositionBroadcast.post(locator(page: 3), on: center, readerToken: token)
        ReadiumPositionBroadcast.post(locator(page: 4), on: center)
        #expect(received == [token, nil])
    }

    @Test("A content tap carries its reader's token (#12)")
    func tapTagged() {
        let token = UUID()
        var received: [UUID?] = []
        let observer = NotificationCenter.default.addObserver(forName: .readerContentTapped, object: nil, queue: nil) {
            received.append($0.readerToken)
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        ReaderTapZoneRouter.dispatch(.toggleChrome, readerToken: token)
        #expect(received.contains(token))
    }

    @Test("A page map from another reader cannot lower this book's end threshold (#21)")
    func pageMapFromAnotherReader() {
        let token = UUID()
        let prompt = ReadingFinishPrompt()
        let shortBook = ReaderPageMap(entries: [.init(label: "1", fraction: 0), .init(label: "2", fraction: 0.5)],
                                      usesPrintLabels: false)
        for note in [
            Notification(name: .readerPageMapDidChange, object: shortBook, userInfo: ReaderEventSource.userInfo(UUID())),
            Notification(name: .readerPageMapDidChange, object: shortBook, userInfo: nil),
        ] where note.readerToken == token {
            prompt.pageMapChanged(note.object as? ReaderPageMap)
        }
        #expect(prompt.effectiveThreshold == ReadingFinishPrompt.threshold)
    }

    @Test("A reopened PDF says where it opened only after the saved page is placed (#17)")
    func pdfOpeningSettled() {
        let viewModel = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: MockPositionStore(), deviceId: "t")
        viewModel.documentDidLoad(totalPages: 100)
        #expect(viewModel.settledOpeningLocator == nil)   // page 0 is a placeholder until then
        #expect(viewModel.restorePosition(from: locator(page: 80)) == 80)
        #expect(viewModel.settledOpeningLocator?.page == 80)
    }

    @Test("A PDF with no saved place opens settled on its first page")
    func pdfOpeningFirstPage() {
        let viewModel = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: MockPositionStore(), deviceId: "t")
        viewModel.documentDidLoad(totalPages: 10)
        _ = viewModel.restorePosition(from: nil)
        #expect(viewModel.settledOpeningLocator?.page == 0)
    }
}
