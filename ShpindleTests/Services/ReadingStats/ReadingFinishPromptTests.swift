// Purpose: Task 0180 review #15 — "Mark as finished?" near the end of the book:
// at ~98%, or on the last page when that page starts earlier (a short EPUB's
// last page can start at 50%: progressions are where a page starts).

import Foundation
import Testing
@testable import Shpindle

@MainActor
@Suite("Mark as finished? threshold (task 0180)")
struct ReadingFinishPromptTests {
    private func map(_ fractions: [Double], printLabels: Bool = false) -> ReaderPageMap {
        ReaderPageMap(entries: fractions.enumerated().map { .init(label: "\($0.offset + 1)", fraction: $0.element) },
                      usesPrintLabels: printLabels)
    }

    private func settle(_ prompt: ReadingFinishPrompt) async {
        for _ in 0..<50 where !prompt.isVisible { await Task.yield() }
    }

    @Test("Without a page map the prompt waits for 98%")
    func defaultThreshold() async {
        let prompt = ReadingFinishPrompt()
        #expect(prompt.effectiveThreshold == 0.98)
        prompt.progressionChanged(0.97) { nil }
        await settle(prompt)
        #expect(!prompt.isVisible)
        prompt.progressionChanged(0.981) { nil }
        await settle(prompt)
        #expect(prompt.isVisible)
    }

    @Test("A short book's last page starts below 98%: reaching it offers the prompt")
    func shortBookLastPage() async {
        let prompt = ReadingFinishPrompt()
        prompt.pageMapChanged(map([0, 0.5]))   // two pages: the last one starts at 50%
        #expect(prompt.effectiveThreshold == 0.5)
        prompt.progressionChanged(0) { nil }
        await settle(prompt)
        #expect(!prompt.isVisible)
        prompt.progressionChanged(0.5) { nil }
        await settle(prompt)
        #expect(prompt.isVisible)
    }

    @Test("A long book keeps 98%; print page labels are not an end signal")
    func longBookAndPrintLabels() {
        let prompt = ReadingFinishPrompt()
        prompt.pageMapChanged(map(stride(from: 0.0, to: 1.0, by: 0.001).map { $0 }))
        #expect(prompt.effectiveThreshold == 0.98)
        let printed = ReadingFinishPrompt()
        printed.pageMapChanged(map([0, 0.3, 0.6], printLabels: true))
        #expect(printed.effectiveThreshold == 0.98)
    }

    @Test("A finished book is not prompted")
    func finishedNotPrompted() async {
        let prompt = ReadingFinishPrompt()
        prompt.progressionChanged(1) { .finished }
        await settle(prompt)
        #expect(!prompt.isVisible)
    }
}
