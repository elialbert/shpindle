// Purpose: Task 0127 — evidence on the rounding suspects for "reopening lands
// one page off". A paged position is saved as the page's start as a chapter
// progression (Readium: scrollX / scrollWidth) and restored by Readium's
// `scrollToPosition` (offset = scrollWidth × progression, snapped down to a
// page after adding 1 px), then confirmed by `ReadiumRestoreCheck`.
//
// - Suspect 3 (rounding at a column boundary): ruled out. Every page of every
//   chapter length goes back to itself, at whole and fractional widths.
// - Suspect 5 (a position re-saved by another device's layout): characterised.
//   It comes back on the same page or an earlier one (more than one when the
//   other layout's pages are much longer), never a later one, so alone it
//   cannot explain Eli's "one after".
//
// @coordinates-with: Shpindle/Views/Reader/ReadiumRestoreCheck.swift,
//   ShpindleUITests/Reader/ReaderRenderReopenTests.swift

import Foundation
import Testing
@testable import Shpindle

@Suite("Reopen page rounding (task 0127)")
struct ReopenPageRoundingTests {
    private static let widths: [Double] = [375, 390, 393, 402, 430, 744, 393.333_333, 402.5]
    private static let href = "OEBPS/chapter1.xhtml"

    /// The progression Readium reports for page `page` of `pages`.
    private static func savedProgression(page: Int, of pages: Int, width: Double) -> Double {
        (Double(page) * width) / (Double(pages) * width)
    }

    /// The page Readium's `scrollToPosition` lands on (utils.js `snapOffset`).
    private static func readiumLanding(_ progression: Double, pages: Int, width: Double) -> Int {
        let value = Double(pages) * width * progression + 1
        return Int(((value - value.truncatingRemainder(dividingBy: width)) / width).rounded())
    }

    private static func shown(page: Int, of pages: Int, width: Double) -> InkDisplayedPage {
        InkDisplayedPage(
            href: href,
            metrics: InkRenderedPageMetrics(
                pageCount: pages, scrollOffsetX: Double(page) * width,
                viewportWidth: width, scrollWidth: Double(pages) * width))
    }

    @Test func everySavedPageComesBackToItself() {
        for width in Self.widths {
            for pages in 1...160 {
                for page in 0..<pages {
                    let saved = Self.savedProgression(page: page, of: pages, width: width)
                    #expect(
                        Self.readiumLanding(saved, pages: pages, width: width) == page,
                        "Readium lands elsewhere: page \(page) of \(pages) at width \(width)")
                }
            }
        }
    }

    @Test func theRestoreCheckAcceptsTheSavedPageAndNoNeighbour() {
        for width in Self.widths {
            for pages in 2...160 {
                for page in 0..<pages {
                    let saved = Self.savedProgression(page: page, of: pages, width: width)
                    let check = { (shown: Int) in
                        ReadiumRestoreCheck.isReached(
                            href: Self.href, progression: saved,
                            on: Self.shown(page: shown, of: pages, width: width), viewWidth: width)
                    }
                    #expect(check(page), "page \(page) of \(pages) at width \(width) not accepted")
                    if page > 0 { #expect(!check(page - 1), "page before \(page) of \(pages) accepted") }
                    if page + 1 < pages { #expect(!check(page + 1), "page after \(page) of \(pages) accepted") }
                }
            }
        }
    }

    /// Another device opens the phone's position on its own layout, reports the
    /// start of the page it shows, and that comes back to the phone.
    @Test func aPositionResavedByAnotherLayoutNeverComesBackLater() {
        let width = 393.0
        var earlier = 0
        for phonePages in 2...60 {
            for otherPages in 2...60 where otherPages != phonePages {
                for page in 0..<phonePages {
                    let saved = Self.savedProgression(page: page, of: phonePages, width: width)
                    let otherPage = Self.readiumLanding(saved, pages: otherPages, width: 700)
                    let resaved = Self.savedProgression(page: otherPage, of: otherPages, width: 700)
                    let back = Self.readiumLanding(resaved, pages: phonePages, width: width)
                    #expect(back <= page, "page \(page) came back later, as \(back)")
                    if back < page { earlier += 1 }
                }
            }
        }
        #expect(earlier > 0)
    }
}
