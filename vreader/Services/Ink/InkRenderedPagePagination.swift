// Purpose: Pure rendered-screen-page pagination metrics and slice mapping for
// §6 ink page resolution (task 0023, review finding #2).
//
// Why this exists:
// Readium publication positions (`positionsByReadingOrder()`) are fixed resource
// slices independent of viewport size, orientation, and font size. Treating
// publication positions as screen pages causes multiple rendered pages to share
// one slice (displaying and erasing ink across the wrong pages) and never
// updates on rotation or font changes. This file maps actual rendered WebView
// pagination (`scrollWidth`, `innerWidth`, rendered `pageCount`) + Readium's
// current `locator.locations.progression` into exact screen-page slices.
//
// @coordinates-with: InkPageResolver.swift, ReadiumEPUBHost+Ink.swift,
//   ReadiumReaderCoordinator.swift, ReadiumReaderCoordinator+LineFit.swift

import Foundation

/// A single Readium publication position anchor within a spine resource (`href`).
/// Used solely to populate `InkChapterPageSlice.positions` for §6 position
/// disambiguation/fallback — never as screen-page boundaries.
struct InkPublicationPosition: Equatable, Sendable {
    let position: Int
    let progression: Double
}

/// Measured rendered pagination of the currently active Readium spine WebView.
struct InkRenderedPageMetrics: Equatable, Sendable {
    /// Total rendered screen pages in this spine resource (`>= 1`).
    let pageCount: Int
    /// Horizontal scroll offset magnitude (`abs(window.scrollX)`, `>= 0`).
    let scrollOffsetX: Double
    /// Rendered viewport width (`window.innerWidth`, `0` when unknown).
    let viewportWidth: Double
    /// Rendered total scrollable width (`scrollingElement.scrollWidth`, `0` when unknown).
    let scrollWidth: Double

    init(
        pageCount: Int,
        scrollOffsetX: Double = 0,
        viewportWidth: Double = 0,
        scrollWidth: Double = 0
    ) {
        self.pageCount = max(1, pageCount)
        self.scrollOffsetX = (scrollOffsetX.isFinite && scrollOffsetX >= 0) ? scrollOffsetX : 0
        self.viewportWidth = (viewportWidth.isFinite && viewportWidth > 0) ? viewportWidth : 0
        self.scrollWidth = (scrollWidth.isFinite && scrollWidth > 0) ? scrollWidth : 0
    }

    static func fromPageCount(_ pageCount: Int) -> InkRenderedPageMetrics {
        InkRenderedPageMetrics(pageCount: pageCount)
    }

    /// Lightweight JS snippet returning `[pageCount, absScrollX, viewportWidth, scrollWidth]`
    /// from the visible paginated Readium spine WebView. Never throws.
    static let measurementScript = """
    (function(){try{
    var r=document.scrollingElement||document.documentElement;
    if(!r){return null;}
    var vw=window.innerWidth||0;
    var sw=r.scrollWidth||0;
    if(!(vw>0&&sw>0)){return null;}
    var sx=Math.abs(window.scrollX||0);
    var pc=Math.max(1,Math.round(sw/vw));
    return [pc,sx,vw,sw];
    }catch(e){return null;}})()
    """

    /// Decodes the JS result of `measurementScript`. Returns `nil` for invalid/unready layouts.
    static func decode(from jsValue: Any?) -> InkRenderedPageMetrics? {
        guard let array = jsValue as? [Any], array.count >= 4,
              let rawCount = Self.doubleValue(array[0]),
              let rawScrollX = Self.doubleValue(array[1]),
              let rawViewportW = Self.doubleValue(array[2]),
              let rawScrollW = Self.doubleValue(array[3]),
              rawCount.isFinite, rawScrollX.isFinite, rawViewportW.isFinite, rawScrollW.isFinite,
              rawViewportW > 0, rawScrollW > 0 else {
            return nil
        }
        let count = max(1, Int(rawCount.rounded()))
        return InkRenderedPageMetrics(
            pageCount: count,
            scrollOffsetX: max(0, rawScrollX),
            viewportWidth: rawViewportW,
            scrollWidth: rawScrollW
        )
    }

    private static func doubleValue(_ value: Any) -> Double? {
        if let number = value as? NSNumber {
            // Reject booleans bridged via NSNumber.
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            return number.doubleValue
        }
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        return nil
    }
}

/// Pure mapper converting rendered pagination metrics + navigator progression into
/// §6 `InkChapterPageSlice` intervals and the active screen page index.
enum InkRenderedPagePagination {

    private static let epsilon: Double = 1e-9

    /// Builds contiguous, non-overlapping `[0, 1]` screen-page slices for a spine
    /// resource from its measured rendered pagination.
    ///
    /// When exact pixel widths (`viewportWidth`, `scrollWidth`) are present, slice
    /// boundaries match Readium's `scrollX / scrollWidth` progression formula exactly
    /// (avoiding sub-pixel drift when `scrollWidth != pageCount * viewportWidth`).
    /// Otherwise falls back to uniform `[i / pageCount, (i + 1) / pageCount]` slices.
    static func slices(
        for metrics: InkRenderedPageMetrics,
        publicationPositions: [InkPublicationPosition] = []
    ) -> [InkChapterPageSlice] {
        let count = max(1, metrics.pageCount)
        let orderedPositions = publicationPositions.sorted {
            if $0.progression == $1.progression { return $0.position < $1.position }
            return $0.progression < $1.progression
        }

        let starts: [Double]
        if metrics.viewportWidth > 0, metrics.scrollWidth > 0 {
            let maxScroll = max(0.0, metrics.scrollWidth - metrics.viewportWidth)
            starts = (0..<count).map { index in
                guard index > 0 else { return 0.0 }
                let rawOffset = min(Double(index) * metrics.viewportWidth, maxScroll)
                return min(max(rawOffset / metrics.scrollWidth, 0.0), 1.0)
            }
        } else {
            starts = (0..<count).map { index in
                Double(index) / Double(count)
            }
        }

        var result: [InkChapterPageSlice] = []
        result.reserveCapacity(count)

        for index in 0..<count {
            let start = starts[index]
            let end = (index + 1 < count) ? max(start, starts[index + 1]) : 1.0
            let isLast = (index == count - 1)
            let range = positionRange(
                start: start,
                end: end,
                isLast: isLast,
                orderedPositions: orderedPositions
            )
            result.append(InkChapterPageSlice(
                pageIndex: index,
                startProgression: start,
                endProgression: end,
                positions: range
            ))
        }
        return result
    }

    /// Resolves the active rendered screen page index (`0..<metrics.pageCount`) from
    /// Readium's current `locator.locations.progression` (falling back to measured
    /// `scrollOffsetX / scrollWidth` when progression is nil).
    static func currentPageIndex(
        locatorProgression: Double?,
        metrics: InkRenderedPageMetrics
    ) -> Int {
        let renderedSlices = slices(for: metrics)
        guard !renderedSlices.isEmpty else { return 0 }

        let effectiveProgression: Double
        if let p = locatorProgression, p.isFinite {
            effectiveProgression = min(max(p, 0.0), 1.0)
        } else if metrics.scrollWidth > 0 {
            effectiveProgression = min(max(metrics.scrollOffsetX / metrics.scrollWidth, 0.0), 1.0)
        } else {
            return 0
        }

        guard let probe = try? InkAnchorBuilder.makeAnchor(
            href: "probe.xhtml",
            progression: effectiveProgression
        ) else {
            return 0
        }
        switch InkPageResolver.resolve(
            locator: probe,
            availableHrefs: ["probe.xhtml"],
            pagesByHref: ["probe.xhtml": renderedSlices]
        ) {
        case .resolved(_, let pageIndex, _):
            return pageIndex
        case .missingHref:
            return 0
        }
    }

    /// Builds the `pagesByHref` slice map and resolves `currentPageIndex` for the
    /// visible Readium page using measured rendered pagination (never treating raw
    /// publication positions as screen pages when rendered metrics exist).
    static func resolveCurrentPageAndSlices(
        currentHref rawCurrentHref: String,
        locatorProgression: Double?,
        locatorPosition: Int?,
        renderedMetricsByHref: [String: InkRenderedPageMetrics],
        publicationPositionsByHref: [String: [InkPublicationPosition]]
    ) -> (currentPageIndex: Int, pagesByHref: [String: [InkChapterPageSlice]]) {
        let currentHref = InkAnchorBuilder.normalizeHref(rawCurrentHref)
        var pagesByHref: [String: [InkChapterPageSlice]] = [:]

        for (rawHref, metrics) in renderedMetricsByHref {
            let href = InkAnchorBuilder.normalizeHref(rawHref)
            let positions = publicationPositionsByHref[href] ?? []
            pagesByHref[href] = slices(for: metrics, publicationPositions: positions)
        }

        if let currentMetrics = renderedMetricsByHref[currentHref] {
            let currentIdx = currentPageIndex(
                locatorProgression: locatorProgression,
                metrics: currentMetrics
            )
            return (currentIdx, pagesByHref)
        }

        // Temporary pre-measurement fallback before the first WebView layout query completes.
        let fallbackSlices: [InkChapterPageSlice]
        if let positions = publicationPositionsByHref[currentHref], !positions.isEmpty {
            fallbackSlices = fallbackSlicesFromPositions(positions)
        } else {
            fallbackSlices = [
                InkChapterPageSlice(
                    pageIndex: 0,
                    startProgression: 0.0,
                    endProgression: 1.0,
                    positions: locatorPosition.map { $0...$0 }
                )
            ]
        }
        pagesByHref[currentHref] = fallbackSlices

        let currentIdx: Int
        if let p = locatorProgression,
           let anchor = try? InkAnchorBuilder.makeAnchor(
               href: currentHref,
               progression: min(max(p, 0.0), 1.0),
               position: locatorPosition.flatMap { $0 >= 1 ? $0 : nil }
           ),
           case .resolved(_, let idx, _) = InkPageResolver.resolve(
               locator: anchor,
               availableHrefs: [currentHref],
               pagesByHref: pagesByHref
           ) {
            currentIdx = idx
        } else {
            currentIdx = 0
        }
        return (currentIdx, pagesByHref)
    }

    // MARK: - Private Helpers

    private static func positionRange(
        start: Double,
        end: Double,
        isLast: Bool,
        orderedPositions: [InkPublicationPosition]
    ) -> ClosedRange<Int>? {
        guard !orderedPositions.isEmpty else { return nil }
        var matched: [Int] = []
        for pos in orderedPositions {
            let inLower = pos.progression + epsilon >= start
            let inUpper = isLast
                ? (pos.progression - epsilon <= end)
                : (pos.progression < end - epsilon)
            if inLower && inUpper {
                matched.append(pos.position)
            }
        }
        if let first = matched.min(), let last = matched.max() {
            return first...last
        }
        // Page sits inside the span of the preceding publication position.
        if let preceding = orderedPositions.last(where: { $0.progression <= start + epsilon }) {
            return preceding.position...preceding.position
        }
        return nil
    }

    private static func fallbackSlicesFromPositions(
        _ positions: [InkPublicationPosition]
    ) -> [InkChapterPageSlice] {
        let ordered = positions.sorted {
            if $0.progression == $1.progression { return $0.position < $1.position }
            return $0.progression < $1.progression
        }
        let count = ordered.count
        return ordered.enumerated().map { index, item in
            let start = min(max(item.progression, 0.0), 1.0)
            let end = (index + 1 < count)
                ? max(start, min(max(ordered[index + 1].progression, 0.0), 1.0))
                : 1.0
            return InkChapterPageSlice(
                pageIndex: index,
                startProgression: start,
                endProgression: end,
                positions: item.position...item.position
            )
        }
    }
}
