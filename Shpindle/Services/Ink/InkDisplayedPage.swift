// Purpose: Identifies the Readium page actually on screen right after a page
// turn (task 0026), so ink can switch pages in step with the turn animation
// instead of waiting for Readium's `locationDidChange` (about 0.3s later, and
// sometimes for a page a cancelled swipe has already turned back from).
//
// Key decisions:
// - The probe reads the spine WebView's own scroll position and resource path,
//   so it reflects the page on screen at that moment, never a queued locator.
// - The page index comes from `scrollX / scrollWidth`, the same quantity
//   Readium reports as the locator's progression, so both pick the same page.
//
// @coordinates-with: InkRenderedPagePagination.swift, InkPageResolver.swift,
//   ReadiumReaderCoordinator+InkLayer.swift, InkPageLayerModel.swift

import Foundation

/// The spine resource and rendered pagination of the page on screen.
struct InkDisplayedPage: Equatable, Sendable {
    /// Normalized reading-order href.
    let href: String
    let metrics: InkRenderedPageMetrics

    /// Returns `[pageCount, absScrollX, viewportWidth, scrollWidth, pathname]`
    /// from the visible spine WebView, or null when not laid out. Never throws.
    static let probeScript = """
    (function(){try{
    var r=document.scrollingElement||document.documentElement;
    if(!r){return null;}
    var vw=window.innerWidth||0;
    var sw=r.scrollWidth||0;
    if(!(vw>0&&sw>0)){return null;}
    var sx=Math.abs(window.scrollX||0);
    var pc=Math.max(1,Math.round(sw/vw));
    return [pc,sx,vw,sw,String(location.pathname||"")];
    }catch(e){return null;}})()
    """

    /// Decodes `probeScript`'s result. nil when unready or the path is not in the reading order.
    static func decode(from jsValue: Any?, readingOrderHrefs: [String]) -> InkDisplayedPage? {
        guard let array = jsValue as? [Any], array.count >= 5,
              let path = array[4] as? String,
              let metrics = InkRenderedPageMetrics.decode(from: Array(array.prefix(4))),
              let href = matchHref(path: path, readingOrderHrefs: readingOrderHrefs) else {
            return nil
        }
        return InkDisplayedPage(href: href, metrics: metrics)
    }

    /// The normalized reading-order href whose path ends `path` on a component
    /// boundary; the longest wins. Both sides compare percent-decoded.
    static func matchHref(path: String, readingOrderHrefs: [String]) -> String? {
        let decodedPath = "/" + trimmedLeadingSlashes(decoded(path))
        var best: String?
        for raw in readingOrderHrefs {
            let href = InkAnchorBuilder.normalizeHref(raw)
            let decodedHref = decoded(href)
            guard !decodedHref.isEmpty,
                  decodedPath.hasSuffix("/" + decodedHref),
                  href.count > (best?.count ?? -1) else { continue }
            best = href
        }
        return best
    }

    private static func decoded(_ value: String) -> String {
        value.removingPercentEncoding ?? value
    }

    private static func trimmedLeadingSlashes(_ value: String) -> String {
        String(value.drop(while: { $0 == "/" }))
    }
}

/// Which page ink resolution should look up.
struct InkPageQuery: Equatable, Sendable {
    let href: String
    /// nil: take the page from the href's measured scroll offset.
    let progression: Double?
    let position: Int?

    /// The probed page when there is one, else Readium's locator. nil while a
    /// turned page is still unidentified, or before anything is known.
    static func current(
        displayedHref: String?,
        awaitingDisplayedPage: Bool,
        locatorHref: String?,
        locatorProgression: Double?,
        locatorPosition: Int?
    ) -> InkPageQuery? {
        guard !awaitingDisplayedPage else { return nil }
        if let displayedHref {
            return InkPageQuery(href: displayedHref, progression: nil, position: nil)
        }
        guard let locatorHref else { return nil }
        return InkPageQuery(
            href: InkAnchorBuilder.normalizeHref(locatorHref),
            progression: locatorProgression,
            position: locatorPosition
        )
    }
}
