// Purpose: Task 0116 — keeps the read-aloud control bar from covering text.
// While the bar is up the reader page is inset by the bar's height, so the page
// (and the spoken line the follow-along scroll brings into view) ends above it.
//
// @coordinates-with: ReaderContainerView.swift, TTSControlBar.swift

import CoreGraphics

enum TTSBarClearance {
    /// Bottom inset for the reader page: the bar's measured height while it is up.
    static func contentBottomInset(barVisible: Bool, barHeight: CGFloat) -> CGFloat {
        guard barVisible, barHeight.isFinite, barHeight > 0 else { return 0 }
        return barHeight
    }

    /// Whether a line whose bottom edge sits at `lineBottom` (in the page's own
    /// coordinates, page height `pageHeight` before inset) is hidden under the bar.
    static func isLineCovered(lineBottom: CGFloat, pageHeight: CGFloat, inset: CGFloat) -> Bool {
        lineBottom > pageHeight - inset
    }

    /// Height of the page that remains visible above the bar.
    static func visiblePageHeight(pageHeight: CGFloat, inset: CGFloat) -> CGFloat {
        max(0, pageHeight - inset)
    }
}
