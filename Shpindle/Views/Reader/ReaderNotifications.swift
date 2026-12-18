// Purpose: Shared notification names and types for reader bridge↔container coordination.
// Extracted from ReaderContainerView.swift (WI-002) — zero logic change.
//
// @coordinates-with ReaderContainerView.swift, EPUBReaderContainerView.swift,
//   PDFReaderContainerView.swift, AnnotationAnchor.swift

import Foundation
import CoreGraphics
import SwiftUI

extension Notification.Name {
    /// Posted by reader bridges when the user taps the content area.
    /// Used by ReaderContainerView to toggle toolbar visibility.
    static let readerContentTapped = Notification.Name("shpindle.readerContentTapped")
    /// Task 0159: PDFKit followed an internal link (object: `PDFLinkJump`).
    static let readerPDFLinkFollowed = Notification.Name("shpindle.readerPDFLinkFollowed")
    /// Posted by ReaderContainerView when the user taps a search result.
    /// The notification's `object` is the `Locator` to navigate to.
    /// Format-specific container views observe this and scroll/navigate accordingly.
    static let readerNavigateToLocator = Notification.Name("shpindle.readerNavigateToLocator")
    /// Posted by text view bridges when the user selects "Highlight" from the edit menu.
    /// The notification's `object` is a `TextSelectionInfo` with selected text and range.
    static let readerHighlightRequested = Notification.Name("shpindle.readerHighlightRequested")
    /// Posted by text view bridges when the user selects "Add Note" from the edit menu.
    /// The notification's `object` is a `TextSelectionInfo` with selected text and range.
    static let readerAnnotationRequested = Notification.Name("shpindle.readerAnnotationRequested")
    /// Posted by reader ViewModels at the end of close(), after recomputeStats completes.
    /// LibraryView observes this to refresh with guaranteed up-to-date stats (bug #45).
    static let readerDidClose = Notification.Name("shpindle.readerDidClose")
    /// Posted by SearchViewModel when the search query changes (including clear).
    /// Reader bridges observe this to dismiss any temporary search highlight.
    static let searchHighlightClear = Notification.Name("shpindle.searchHighlightClear")
    /// Posted by format-specific readers when the user selects text for annotation.
    /// The notification's `object` is a `ReaderSelectionEvent` carrying the anchor and rect.
    static let readerTextSelected = Notification.Name("shpindle.readerTextSelected")
    /// Posted by format-specific containers when the reading position changes.
    /// The notification's `object` is the current `Locator`.
    static let readerPositionDidChange = Notification.Name("shpindle.readerPositionDidChange")
    /// Task 0223: the chapter fraction on screen changed without a new locator (the range is
    /// in userInfo, absent when unknown).
    static let readerVisibleRangeDidChange = Notification.Name("shpindle.readerVisibleRangeDidChange")
    /// Task 0223: asks the reader to re-announce the visible range (the Annotations sheet opening).
    static let readerRefreshVisibleRange = Notification.Name("shpindle.readerRefreshVisibleRange")
    /// Posted by TapZoneOverlay when the user taps the "previous page" zone.
    static let readerPreviousPage = Notification.Name("shpindle.readerPreviousPage")
    /// Posted by TapZoneOverlay when the user taps the "next page" zone.
    static let readerNextPage = Notification.Name("shpindle.readerNextPage")
    /// Posted by the selection menu's Look Up.
    /// The notification's `object` is a `TextSelectionInfo` with selected text and range.
    static let readerDefineRequested = Notification.Name("shpindle.readerDefineRequested")
    /// Translate the selection with the system overlay (task 0059).
    static let readerTranslateRequested = Notification.Name("shpindle.readerTranslateRequested")
    /// Feature #78: posted by `SelectionPopoverActionRouter` when the user taps
    /// "Read" on a selection. `object` is the `TextSelectionInfo`. The TTS host
    /// reads the selection aloud (preempts any active book-reading session).
    static let readerReadAloudRequested = Notification.Name("shpindle.readerReadAloudRequested")
    /// Posted when the reader's selection goes away without a tap on the
    /// selection menu, so the menu closes too.
    static let readerSelectionPopoverCancelled = Notification.Name("shpindle.readerSelectionPopoverCancelled")
    /// Posted by HighlightListViewModel when a highlight is deleted from the annotations panel.
    /// The notification's `object` is the highlight UUID string. (bug #78)
    /// Reader containers observe this to remove the visual highlight immediately.
    static let readerHighlightRemoved = Notification.Name("shpindle.readerHighlightRemoved")
    /// Posted by reader bridges (TXT/MD/EPUB/Foliate/PDF) when the user
    /// taps an existing highlight in the content area.
    /// The notification's `object` is a `ReaderHighlightTapEvent` carrying
    /// the highlight's UUID and a `sourceRect`. Feature #64's
    /// `HighlightPopoverModifier` observes this to open the unified
    /// highlight-action popover anchored at `sourceRect` — see the doc on
    /// `ReaderHighlightTapEvent.sourceRect` for the cross-bridge
    /// coordinate-space contract. (Originally feature #53 / GH #596; the
    /// feature-#53 long-press `UIMenu` was replaced by the unified popover and
    /// torn down in feature #64 WI-10 — this notification is the surviving,
    /// now tap-triggered, entry point.)
    static let readerHighlightTapped = Notification.Name("shpindle.readerHighlightTapped")
    /// Feature #1121: a programmatic "navigate then auto-open the editor" request
    /// from the HighlightsSheet Edit handoff. Object is a `ReaderHighlightEditRequest`.
    /// The per-format bridge resolves the highlight after re-render and re-posts a
    /// `readerHighlightTapped` with `openInEditMode: true`.
    static let readerHighlightEditRequested = Notification.Name("shpindle.readerHighlightEditRequested")
    /// Posted after annotation import completes (bug #88).
    /// Reader containers observe this to re-render persisted highlights.
    static let readerHighlightsDidImport = Notification.Name("shpindle.readerHighlightsDidImport")
    /// Feature #86 WI-2: the single **mutation-complete** bus for the reader's own
    /// annotations. Posted by `PersistenceActor` AFTER a successful save at every
    /// highlight / bookmark / standalone-annotation mutation chokepoint
    /// (add·remove·update) — so it fires once persistence has actually landed,
    /// unlike the request-time `.reader*Requested` notifications which fire before
    /// the async persistence runs.  No payload — observers refetch by book key.
    static let readerAnnotationsDidChange = Notification.Name("shpindle.readerAnnotationsDidChange")
    /// Feature #60 WI-6b: posted by the shared `ReaderBottomChrome`
    /// toolbar when the user taps one of its four buttons.
    /// `ReaderContainerView` observes these and presents the matching
    /// sheet/panel. Posting (rather than threading handler closures
    /// through the per-format host views) keeps `ReaderBottomChrome`
    /// composable inside any container with no extra plumbing.
    static let readerOpenContents = Notification.Name("shpindle.readerOpenContents")
    static let readerOpenNotes = Notification.Name("shpindle.readerOpenNotes")
    static let readerOpenDisplay = Notification.Name("shpindle.readerOpenDisplay")
    /// Task 0078: posted when the user taps the page label in the bottom chrome.
    /// `ReaderContainerView` presents the Go to page sheet.
    static let readerOpenGoToPage = Notification.Name("shpindle.readerOpenGoToPage")
    /// Task 0078: posted with a whole-book fraction (`object` is a `Double`) to
    /// jump there. The format host seeks exactly as a scrubber release does.
    static let readerGoToFraction = Notification.Name("shpindle.readerGoToFraction")
    /// Task 0078: posted by the format host once its `ReaderPageMap` is ready
    /// (`object` is the map). Display only; never synced.
    static let readerPageMapDidChange = Notification.Name("shpindle.readerPageMapDidChange")
    /// Task 0197: posted by a reader (with its token) when the screen on show is
    /// the last of the book and the position alone could not say so (a short EPUB
    /// whose last screen starts before the last position). The reading-session
    /// tracker finishes the book on it.
    static let readerReachedEnd = Notification.Name("shpindle.readerReachedEnd")
    /// Task 0023: posted by the bottom chrome toolbar Draw button to enter/exit
    /// translucent highlighter ink draw mode.
    static let readerToggleDrawMode = Notification.Name("shpindle.readerToggleDrawMode")
    /// Feature #60 WI-6c / Feature #56 WI-8: posted by the reader
    /// More-menu popover (`ReaderMorePopover`) when the user taps a row.
    /// `ReaderContainerView` observes these and runs the matching
    /// action. Posting (rather than threading closures through the
    /// shared `ReaderTopChrome` and per-format hosts) keeps the
    /// popover composable in one place. Each maps 1:1 from a
    /// `ReaderMoreMenuRow` case via `ReaderMoreMenuRow.notification`
    /// — the declared row set may grow over time (WI-8 added two
    /// rows; WI-15 may rename one); the inverse `init?(notification:)`
    /// is the single source of truth for the round-trip.
    ///
    /// `.readerMoreBookDetails` opens the reader Book Details
    /// sheet (`BookDetailsSheet`, feature #61).
    ///
    /// Feature #99: every More-menu row post carries
    /// `userInfo: ["fingerprintKey": String]` when the key is available.
    static let readerMoreReadAloud = Notification.Name("shpindle.readerMoreReadAloud")
    static let readerMoreBookDetails = Notification.Name("shpindle.readerMoreBookDetails")
    static let readerMoreShareBook = Notification.Name("shpindle.readerMoreShareBook")
    static let readerMoreExportAnnotations = Notification.Name("shpindle.readerMoreExportAnnotations")
    static let readerMoreReportProblem = Notification.Name("shpindle.readerMoreReportProblem")
    /// Posted when a footnote link is detected in EPUB content (foliate-js).
    /// Object is [String: String] with "href" and "text" keys.
    static let epubFootnoteDetected = Notification.Name("shpindle.epubFootnoteDetected")
    /// Feature #60 WI-7c1: posted by a reader bridge when the user
    /// finishes a long-press selection. The
    /// `SelectionPopoverPresenterModifier` observes this and presents
    /// `SelectionPopoverView` (WI-7a) as a SwiftUI sheet; actions
    /// route through `SelectionPopoverActionRouter` (WI-7b). Bridges
    /// should suppress their legacy `UIMenu` when they post this
    /// (the swap landed per-bridge across WI-7c2..7c5).
    ///
    /// WI-7c5a: the notification's `object` is a
    /// `SelectionPopoverRequestPayload` (`selection` +
    /// optional `requestToken`). A producer that still posts a bare
    /// `TextSelectionInfo` decodes as a tokenless payload —
    /// `SelectionPopoverRequest.payload(from:)` handles both shapes.
    static let readerSelectionPopoverRequested = Notification.Name("shpindle.readerSelectionPopoverRequested")
}

/// Carries text selection info from bridges to container views via NotificationCenter.
struct TextSelectionInfo: Equatable, Sendable {
    let selectedText: String
    let startUTF16: Int
    let endUTF16: Int
    /// Task 0126: where Read on this selection starts in the book (EPUB). Nil
    /// for formats that speak only the selected text.
    var ttsAnchor: TTSStartAnchor? = nil
}

// MARK: - Highlight color resolution (Feature #60 WI-7c2)

/// Extract the highlight color from a `.readerHighlightRequested`
/// notification's `userInfo`. Falls back to `"yellow"` when:
/// - `userInfo` is missing entirely (legacy producers — the
///   UIMenu callers from chunked TXT / MD bridges before
///   WI-7c3..7c5 land — don't set it)
/// - the `"color"` key holds a non-String value (drifted producer)
///
/// The post-popover producer (WI-7b `SelectionPopoverActionRouter`)
/// sets `userInfo["color"]` to the chosen
/// `NamedHighlightColor.rawValue` (`"yellow"` / `"pink"` /
/// `"green"` / `"blue"`).
@MainActor
func resolveHighlightColor(from notification: Notification) -> String {
    guard let color = notification.userInfo?["color"] as? String else { return "yellow" }
    LastHighlightColor.record(color)  // Task 0233: a picked colour becomes the Note default
    return color
}

/// Cross-format selection event for the annotation pipeline.
/// Posted via `.readerTextSelected` notification when the user selects text
/// in any reader format (EPUB, PDF, TXT/MD).
struct ReaderSelectionEvent: Sendable {
    /// The selected text content.
    let selectedText: String
    /// Format-specific anchor identifying the exact location of the selection.
    let anchor: AnnotationAnchor
    /// Screen rect of the selection, for popup positioning.
    let sourceRect: CGRect
}

/// Carries a PDF highlight anchor and color for creating a visible annotation.
/// Used by PDFReaderContainerView to pass data to PDFViewBridge via state.
struct PDFHighlightNotificationPayload {
    let anchor: AnnotationAnchor
    let color: String
}

/// Carries the tap event for an existing highlight. Posted via
/// `.readerHighlightTapped` from any reader format's bridge; observed by
/// feature #64's `HighlightPopoverModifier` to open the unified
/// highlight-action popover.
///
/// **`sourceRect` coordinate-space contract (Bug #203 / GH #743)**: the rect
/// must be in the coordinate space of the same `UIView` the bridge supplies
/// as the popover's `hostViewProvider`. `UIKitHighlightPopoverPresenter` feeds
/// it to `UIPopoverPresentationController.sourceRect`, which UIKit interprets
/// in the host view's coords. Per-bridge:
///   - TXT (non-chunked): textView-local; presenter view is the textView.
///   - TXT chunked: tableView-local; presenter view is the tableView. The
///     chunked gesture wrapper converts textView-local rects from the
///     pure-point overload via `textView.convert(_, to: tableView)`.
///   - EPUB: webView-local from JS `getBoundingClientRect()`; presenter
///     view is the webView.
///   - PDF: pdfView-local via `pdfView.convert(hit.bounds, from: page)`.
///   - Foliate (AZW3/MOBI): `.zero` (known follow-up — Foliate JS doesn't
///     forward annotation rects yet); with no rect the unified popover
///     resolves to its bottom-sheet form.
/// Window-space rects (the pre-Bug-#203 contract) anchored the popover
/// off-screen whenever the host UIView was offset within its window.
struct ReaderHighlightTapEvent: Sendable, Equatable {
    let highlightID: UUID
    let sourceRect: CGRect
    /// Feature #1121: when true the unified popover opens directly in `.editing`
    /// mode (the "Edit handoff" auto-open from the HighlightsSheet Notes menu).
    /// Defaults false so every existing tap-driven producer + behavior is
    /// unchanged. A real user tap always leaves this false.
    var openInEditMode: Bool = false
}

/// Feature #1121: a programmatic request to navigate to a highlight and then
/// auto-open its editor. Posted by the HighlightsSheet "Edit" handoff; observed
/// by the mounted `HighlightPopoverModifier`, which — after a short navigation
/// settle — resolves the highlight (book-scoped) and opens the unified card in
/// editing mode via the `.zero`-rect sheet form (format-agnostic; no per-format
/// anchor rect needed). Carries the book key + a single-flight token so a
/// stale/superseded request (the user tapped another highlight, triggered a
/// newer edit, or the request targets a different book) is ignored.
struct ReaderHighlightEditRequest: Sendable, Equatable {
    let highlightID: UUID
    /// The book the request targets — observers ignore a mismatch.
    let bookFingerprintKey: String
    /// Monotonic per-session token; a newer request supersedes an older one.
    let token: UUID
}

/// Marks Contents row jumps on the shared locator notification.
enum ReaderNavigationIntent {
    static let performanceKey = "readerPerformanceOperation"
    static let contentsKey = "fromContents"
    /// Task 0159: a `ReaderJumpSource`. Absent means `.other` (still recorded).
    static let sourceKey = "readerJumpSource"
    /// Task 0173: the server locator JSON (`Data`) of a synced position. Its
    /// content anchor is carried into the jump; the legacy locator has none.
    static let locatorDataKey = "readerLocatorData"

    /// The jump's source, from a `.readerNavigateToLocator` post's userInfo.
    static func source(from userInfo: [AnyHashable: Any]?) -> ReaderJumpSource {
        if let source = userInfo?[sourceKey] as? ReaderJumpSource { return source }
        return userInfo?[contentsKey] as? Bool == true ? .contents : .other
    }

    /// The userInfo for a jump from `source`.
    static func userInfo(_ source: ReaderJumpSource) -> [AnyHashable: Any] {
        [sourceKey: source, performanceKey: source.performanceOperation, contentsKey: source == .contents]
    }
}

/// Task 0180: which reader posted a position, page map or content tap. The
/// reader's `ReaderContainerView.readerToken` rides in `userInfo`, so a
/// consumer can ignore a replaced reader's late event (even for the same book).
enum ReaderEventSource {
    static let tokenKey = "shpindle.readerToken"
    /// On `.readerReachedEnd`: whether the checked screen is the last (Bool).
    static let isLastScreenKey = "shpindle.readerIsLastScreen"
    /// On `.readerPositionDidChange`: the chapter fraction on screen, [lower, upper] (Double).
    static let visibleRangeKey = "shpindle.readerVisibleRange"

    static func userInfo(_ token: UUID?) -> [AnyHashable: Any]? {
        token.map { [tokenKey: $0] }
    }
}

extension Notification {
    /// The token of the reader that posted it, when it said.
    var readerToken: UUID? { userInfo?[ReaderEventSource.tokenKey] as? UUID }

    /// The chapter fraction on screen when the reader said (task 0223).
    var visibleRange: ClosedRange<Double>? {
        guard let pair = userInfo?[ReaderEventSource.visibleRangeKey] as? [Double],
              pair.count == 2, pair[0] <= pair[1] else { return nil }
        return pair[0]...pair[1]
    }
}

extension EnvironmentValues {
    /// Task 0180: the enclosing `ReaderContainerView`'s reader token, for
    /// readers that post events without being handed it.
    @Entry var readerInstanceToken: UUID?
}
