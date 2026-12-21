// Purpose: UIViewRepresentable wrapping PDFKit's PDFView for PDF rendering.
// Provides page change notifications, page navigation, zoom control,
// text selection observation, highlight annotation lifecycle,
// and password unlock delegation back to the ViewModel.
//
// Key decisions:
// - Uses PDFKit (system framework) for rendering — no third-party dependencies.
// - Coordinator calls ViewModel directly (avoids protocol conformance issues on struct).
// - Page change notification via NotificationCenter (PDFViewPageChanged).
// - Selection change notification via PDFViewSelectionChanged — posts ReaderSelectionEvent.
// - Zoom level configurable; defaults to autoScale for fit-width.
// - Non-editable: read-only display mode.
// - restorePage (a PDFPageRequest) applied once per request.
// - Tap gesture gated on currentSelection == nil to avoid clearing active selection.
// - Highlight restoration and creation processed via updateUIView from container state.
//
// @coordinates-with: PDFReaderViewModel.swift, PDFReaderContainerView.swift,
//   PDFAnnotationBridge.swift, ReaderNotifications.swift

#if canImport(UIKit)
import SwiftUI
import PDFKit

/// A request to show a page. Each request has its own identity, so asking
/// again for the page last asked for (after the reader scrolled away)
/// navigates again; re-rendering with the same request does not.
struct PDFPageRequest: Equatable, Sendable {
    let page: Int
    let id = UUID()
}

/// SwiftUI wrapper for PDFKit's PDFView.
struct PDFViewBridge: UIViewRepresentable {
    let url: URL
    var restorePage: PDFPageRequest?
    var password: String?
    /// Incremented on each password submission to trigger re-unlock even with same password.
    var passwordAttemptId: Int = 0
    let viewModel: PDFReaderViewModel
    /// Initial highlights. A non-nil value also signals that the saved page is ready.
    var highlightRecords: [HighlightRecord]?
    /// Anchor + color for a newly created highlight. Processed once then cleared via the ID.
    var pendingHighlight: PDFHighlightNotificationPayload?
    /// Incremented each time a new highlight is created, to trigger processing in updateUIView.
    var pendingHighlightId: Int = 0
    /// Bumped by the container to drop the current selection.
    var clearSelectionID: Int = 0
    /// Whether the container has a selection menu open; scrolling only moves one.
    var isSelectionMenuActive = false
    /// Temporary search highlight text to find and select on the current page (bug #43).
    /// When set, updateUIView uses PDFDocument.findString to locate and select the text.
    var searchHighlightText: String?
    /// Phase R4: renderer for managing highlight annotations with ID tracking.
    var highlightRenderer: PDFHighlightRenderer?
    /// Task 0099: teammates' read-only highlights (own map; never the user's store).
    var teammateRenderer: PDFTeammateAnnotationRenderer?
    /// Bug #198: reader theme used to flip the PDFView gutter background
    /// (the area surrounding the rendered PDF page). When nil, falls back to
    /// PDFKit's default (light gray) — preserves the old behavior for any
    /// caller that hasn't been wired through. Page-interior pixels are still
    /// rendered by PDFKit from the source PDF (white for typical text PDFs);
    /// inverting page colors in dark mode is a separate feature.
    /// The reader color theme — drives the PDF gutter background tint.
    /// Feature #60 WI-11: migrated from the legacy `ReaderTheme`.
    var theme: ReaderThemeV2?

    /// Bug #239 — current reader layout preference. When `.paged`, the tap
    /// recognizer's `handleTap` routes side-zone taps to `.readerNextPage` /
    /// `.readerPreviousPage` via `ReaderTapZoneRouter`. In `.scroll` /
    /// the safe `nil` default (the PDF default mode), every tap collapses
    /// to `.readerContentTapped` — the legacy chrome-toggle behavior.
    var layout: EPUBLayoutPreference?

    func makeUIView(context: Context) -> PDFView {
        context.coordinator.readerToken = context.environment.readerInstanceToken
        let pdfView = SelectionMenuSuppressingPDFView()
        pdfView.alpha = 0
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        #if DEBUG
        // Task 0205: how many bridges a PDF open makes (see LiveReaderObjects).
        LiveReaderObjects.track(context.coordinator, as: "pdfBridgeCoordinator")
        #endif

        // Accessibility
        pdfView.accessibilityIdentifier = "pdfView"

        // Bug #348: no system scroll indicator on the reading surface —
        // PDFView wraps its scroller privately.
        ReaderScrollIndicatorPolicy.hideIndicators(in: pdfView)

        // Bug #198: theme the PDFView gutter so Dark theme produces a
        // visibly dark background around the page, matching Sepia / Light
        // behavior (which previously only flipped the chrome bar).
        context.coordinator.lastAppliedTheme = Self.applyThemeIfChanged(
            pdfView: pdfView,
            theme: theme,
            lastAppliedTheme: context.coordinator.lastAppliedTheme
        )

        context.coordinator.pdfView = pdfView
        context.coordinator.viewModel = viewModel
        context.coordinator.highlightRenderer = highlightRenderer
        context.coordinator.teammateRenderer = teammateRenderer
        teammateRenderer?.pdfView = pdfView
        // Bug #239 — seed the layout snapshot so the first tap honors the
        // current paged/scroll mode.
        context.coordinator.pagedLayout = layout
        context.coordinator.isSelectionMenuActive = isSelectionMenuActive

        // Tap gesture for toolbar toggle (bug #32 — same pattern as TXT #21).
        // Feature #64 WI-7: a tap that hits a persisted highlight annotation
        // posts `.readerHighlightTapped` (the unified popover's trigger) via
        // `handleTap` — see `Coordinator.handleTap`.
        let tapGesture = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        tapGesture.delegate = context.coordinator
        pdfView.addGestureRecognizer(tapGesture)

        // Observe page changes
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.pageDidChange(_:)),
            name: .PDFViewPageChanged,
            object: pdfView
        )

        // Observe selection changes for annotation pipeline
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.selectionDidChange(_:)),
            name: .PDFViewSelectionChanged,
            object: pdfView
        )

        #if DEBUG
        PDFRenderRecorder.attach(to: pdfView)
        #endif

        loadDocument(into: pdfView, coordinator: context.coordinator)

        return pdfView
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        context.coordinator.readerToken = context.environment.readerInstanceToken
        // Bug #198: re-apply theme background when the user switches theme
        // mid-session. The reverse path (concrete-theme -> nil) isn't
        // handled because it doesn't exist in production wiring
        // (ReaderContainerView always threads the live settingsStore) and
        // previews start nil with lastAppliedTheme also nil so the
        // inconsistency never materializes.
        context.coordinator.lastAppliedTheme = Self.applyThemeIfChanged(
            pdfView: pdfView,
            theme: theme,
            lastAppliedTheme: context.coordinator.lastAppliedTheme
        )

        // Re-bind the renderer on every update — `highlightRenderer` is owned
        // by `PDFReaderContainerView` as `@State` and feeds the coordinator's
        // tap hit-test (`resolveHighlightTapEvent`).
        context.coordinator.highlightRenderer = highlightRenderer
        context.coordinator.teammateRenderer = teammateRenderer
        // Bug #239 — keep the layout snapshot current so a user toggling
        // Paged ↔ Scroll mid-session re-routes the next tap immediately.
        context.coordinator.pagedLayout = layout
        context.coordinator.isSelectionMenuActive = isSelectionMenuActive

        // Handle password retry: if attempt ID changed, try unlocking
        if let password,
           passwordAttemptId != context.coordinator.lastPasswordAttemptId,
           let document = pdfView.document, document.isLocked {
            context.coordinator.lastPasswordAttemptId = passwordAttemptId
            let unlocked = document.unlock(withPassword: password)
            if unlocked {
                let totalPages = document.pageCount
                viewModel.passwordAccepted(totalPages: totalPages)
                // Restore page after unlock
                if let page = restorePage?.page,
                   page < document.pageCount,
                   let pdfPage = document.page(at: page) {
                    pdfView.go(to: pdfPage)
                }
            } else {
                viewModel.passwordRejected()
            }
        }

        if clearSelectionID != context.coordinator.lastClearSelectionID {
            context.coordinator.lastClearSelectionID = clearSelectionID
            pdfView.clearSelection()
        }

        // Navigate to the requested page once per request.
        if let document = pdfView.document, !document.isLocked {
            context.coordinator.lastRestoreRequest = Self.applyPageRequest(
                restorePage, to: pdfView, last: context.coordinator.lastRestoreRequest)
        }

        // Bind the live, unlocked PDFDocument into the renderer as soon as it's
        // available, even with no saved highlights. For highlighted books the
        // restore branch below calls `setDocument` again, a no-op once the
        // identity matches.
        if let renderer = highlightRenderer,
           let document = pdfView.document,
           !document.isLocked {
            renderer.setDocument(document)
        }

        // Restore saved highlights (once, after document loads)
        if let records = highlightRecords,
           !context.coordinator.didRestoreHighlights,
           let document = pdfView.document,
           !document.isLocked {
            context.coordinator.didRestoreHighlights = true
            // Phase R4: use renderer to track annotation map (needed for delete)
            if let renderer = highlightRenderer {
                renderer.setDocument(document)
                renderer.restore(records: records)
            } else {
                PDFAnnotationBridge.restoreHighlights(for: document, from: records)
            }
            pdfView.alpha = 1
            // Task 0165: page reports were dropped until now; check PDFKit
            // reached the page the open placed.
            context.coordinator.reportCurrentPage()
        }

        // Create visible annotation for a newly persisted highlight
        // Note: When coordinator is active, new highlights go through renderer.apply()
        // instead of this path. This remains as fallback for pre-coordinator create.
        if let highlight = pendingHighlight,
           pendingHighlightId != context.coordinator.lastPendingHighlightId,
           let document = pdfView.document,
           !document.isLocked {
            context.coordinator.lastPendingHighlightId = pendingHighlightId
            PDFAnnotationBridge.createHighlightFromAnchor(
                highlight.anchor, color: highlight.color, in: document
            )
        }

        // Temporary search highlight via text selection (bug #43)
        if let searchText = searchHighlightText,
           searchText != context.coordinator.lastSearchHighlightText,
           let document = pdfView.document,
           !document.isLocked {
            context.coordinator.lastSearchHighlightText = searchText
            // Issue 7: Cancel any previous clear timer to prevent stale timer
            // from clearing the wrong selection during fast navigation.
            context.coordinator.clearSearchWorkItem?.cancel()
            // Delay slightly to allow page navigation to complete before searching
            let pdfViewRef = pdfView
            let coordinator = context.coordinator
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let selections = document.findString(searchText, withOptions: .caseInsensitive)
                // Issue 1: Filter selections to the current (target) page.
                // findString returns matches across the entire document. For duplicate
                // quotes, pick the match on the page we just navigated to.
                let targetPage = pdfViewRef.currentPage
                let match = selections.first(where: { sel in
                    guard let targetPage else { return true }
                    return sel.pages.contains(targetPage)
                }) ?? selections.first
                if let match {
                    // Issue 2: Suppress selectionDidChange while setting search selection.
                    coordinator.isSearchHighlighting = true
                    pdfViewRef.setCurrentSelection(match, animate: true)
                    coordinator.isSearchHighlighting = false
                    // Issue 7: Use cancellable DispatchWorkItem for auto-clear.
                    let clearItem = DispatchWorkItem { [weak pdfViewRef, weak coordinator] in
                        pdfViewRef?.clearSelection()
                        // Issue 6: Reset lastSearchHighlightText so the same quote
                        // can be navigated to again after the highlight clears.
                        coordinator?.lastSearchHighlightText = nil
                        coordinator?.clearSearchWorkItem = nil
                    }
                    coordinator.clearSearchWorkItem = clearItem
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: clearItem)
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    // MARK: - Private

    private func loadDocument(into pdfView: PDFView, coordinator: Coordinator) {
        let fileURL = url
        let pwd = password
        let restorePage = restorePage
        let viewModel = viewModel

        Task.detached {
            guard let document = PDFDocument(url: fileURL) else {
                await MainActor.run {
                    viewModel.documentDidFailToLoad(error: "Failed to load PDF document.")
                }
                return
            }

            await MainActor.run {
                pdfView.document = document
                #if DEBUG
                LiveReaderObjects.track(pdfView, as: "pdfView")
                LiveReaderObjects.track(document, as: "pdfDocument")
                #endif

                if document.isLocked {
                    if let pwd, document.unlock(withPassword: pwd) {
                        viewModel.documentDidLoad(totalPages: document.pageCount)
                    } else {
                        viewModel.documentNeedsPassword()
                    }
                } else {
                    let totalPages = document.pageCount
                    viewModel.documentDidLoad(totalPages: totalPages)

                    if let restorePage, restorePage.page < totalPages,
                       let pdfPage = document.page(at: restorePage.page) {
                        coordinator.lastRestoreRequest = restorePage
                        pdfView.go(to: pdfPage)
                    }
                }
            }
        }
    }

    // MARK: - Page requests

    /// Goes to `request`'s page unless it is the request already applied
    /// (`last`). Compared by identity, not page number: a new seek to the
    /// page sought last time must navigate even though the number is the
    /// same (PR #126 review). Returns the request now applied.
    static func applyPageRequest(
        _ request: PDFPageRequest?, to pdfView: PDFView, last: PDFPageRequest?
    ) -> PDFPageRequest? {
        guard let request, request != last else { return last }
        if let document = pdfView.document, request.page >= 0, request.page < document.pageCount,
           let page = document.page(at: request.page) {
            pdfView.go(to: page)
        }
        return request
    }

    // MARK: - Theme application (bug #198)

    /// Sets `pdfView.backgroundColor` from the supplied `ReaderThemeV2`'s
    /// `backgroundColor` token so the gutter area surrounding the rendered
    /// PDF page reflects the reader theme (Paper / Sepia / Dark /
    /// Photo) instead of staying on PDFKit's default light gray. Pure
    /// helper — testable without a real UIViewRepresentable construction.
    /// Does NOT invert the rendered page pixels; PDFKit continues to draw
    /// the source PDF's own colors (typically white pages with black
    /// text). Inverting the page interior in dark theme is a separate
    /// feature. (Feature #60 WI-11: migrated from the legacy `ReaderTheme`.)
    static func applyThemeBackground(to pdfView: PDFView, theme: ReaderThemeV2) {
        pdfView.backgroundColor = theme.backgroundColor
    }

    /// Gated reapplication used by `makeUIView` / `updateUIView`. When `theme`
    /// is non-nil and differs from `lastAppliedTheme`, applies it and returns
    /// the new last-applied value; otherwise returns `lastAppliedTheme`
    /// unchanged so an unrelated update (page nav, scroll fraction) doesn't
    /// redundantly reset the background. Extracted so tests can drive the
    /// exact production code path with a real `PDFView` and assert against
    /// `pdfView.backgroundColor` directly.
    static func applyThemeIfChanged(
        pdfView: PDFView,
        theme: ReaderThemeV2?,
        lastAppliedTheme: ReaderThemeV2?
    ) -> ReaderThemeV2? {
        guard let theme, lastAppliedTheme != theme else { return lastAppliedTheme }
        applyThemeBackground(to: pdfView, theme: theme)
        return theme
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var viewModel: PDFReaderViewModel?
        /// Task 0180: the reader's token, carried on the content taps it posts.
        var readerToken: UUID?
        weak var pdfView: PDFView?
        /// The page request last applied, so `updateUIView` applies each once.
        var lastRestoreRequest: PDFPageRequest?
        /// Tracks the last password attempt ID to detect retries (including same password).
        var lastPasswordAttemptId: Int = 0
        /// Whether saved highlights have been restored on this document.
        var didRestoreHighlights: Bool = false
        /// Tracks the last processed pending highlight ID to avoid re-creating.
        var lastPendingHighlightId: Int = 0
        /// Tracks the last processed selection-clear request.
        var lastClearSelectionID: Int = 0
        /// Mirrors the bridge's `isSelectionMenuActive`.
        var isSelectionMenuActive = false
        /// Moves the selection menu along when the page scrolls under it.
        private var scrollObservation: NSKeyValueObservation?
        private weak var observedScrollView: UIScrollView?
        /// Tracks the last search highlight text to avoid re-processing (bug #43).
        /// Reset to nil when the auto-clear timer fires so the same quote can be
        /// navigated to again (Issue 6).
        var lastSearchHighlightText: String?
        /// When true, suppresses selectionDidChange from posting .readerTextSelected
        /// (prevents search highlight from opening the highlight action sheet).
        var isSearchHighlighting: Bool = false
        /// Bug #198: tracks the last applied reader theme so updateUIView only
        /// re-applies `applyThemeBackground` when the user actually switched.
        /// Feature #60 WI-11: migrated from the legacy `ReaderTheme`.
        var lastAppliedTheme: ReaderThemeV2?
        /// Feature #64 WI-7: weak reference to the renderer that owns the
        /// `[UUID: [PDFAnnotation]]` map. `handleTap` consults this to detect
        /// taps on highlight annotations and post `.readerHighlightTapped`
        /// (the unified popover's trigger) before falling through to the
        /// chrome-toggle path.
        weak var highlightRenderer: PDFHighlightRenderer?
        weak var teammateRenderer: PDFTeammateAnnotationRenderer?
        /// Cancellable work item for the selection auto-clear timer (Issue 7).
        /// Stored so a new search highlight can cancel the previous timer, preventing
        /// a stale timer from clearing the wrong selection.
        var clearSearchWorkItem: DispatchWorkItem?

        /// Bug #239 — current layout preference, mirrored from the bridge's
        /// `layout` parameter on every `makeUIView` / `updateUIView`. The
        /// PDF tap handler consults this via `ReaderTapZoneRouter` so a
        /// side-tap in `.paged` layout posts `.readerNextPage` /
        /// `.readerPreviousPage` instead of toggling chrome. In `.scroll`
        /// (PDFKit's `.singlePageContinuous` default) every tap collapses
        /// to `.readerContentTapped`.
        var pagedLayout: EPUBLayoutPreference?

        /// Task 0159: a link touched at touch-down, recorded when PDFKit moves.
        var linkTracker = PDFLinkTracker()

        @objc func pageDidChange(_ notification: Notification) {
            reportCurrentPage()
        }

        /// Reports PDFKit's page to the view model. Task 0165: if the open's
        /// placement is still held, PDFKit is sent back to it.
        func reportCurrentPage() {
            observeLinkTouchGestures()
            guard didRestoreHighlights, let pdfView,
                  let currentPage = pdfView.currentPage,
                  let document = pdfView.document else {
                return
            }
            let pageIndex = document.index(for: currentPage)
            // Task 0160: the reader's own scrolling or zooming is not a link.
            if let scrollView = linkGestureScrollView,
               scrollView.isDragging || scrollView.isZooming || scrollView.isDecelerating {
                linkTracker.gestureBegan()
                viewModel?.readerMovedPage()
                // PDFKit's own scrolling: a swipe, its speed is not read.
                PositionTrace.noteIntent(.swipe(forward: pageIndex >= (viewModel?.currentPageIndex ?? 0), velocity: 0))
            }
            if let link = linkTracker.pageChanged(to: pageIndex, at: CACurrentMediaTime()) {
                NotificationCenter.default.post(name: .readerPDFLinkFollowed, object: link)
            }
            if let placed = viewModel?.pageDidChange(to: pageIndex), let page = document.page(at: placed) {
                // Not from inside PDFKit's own page-change notification.
                // A touch meanwhile releases the hold: then the page is theirs.
                DispatchQueue.main.async { [weak self, weak pdfView] in
                    self?.applyCorrection(to: page, placed: placed, in: pdfView)
                }
            }
        }

        /// Task 0165 review: sends PDFKit back to the placed page if the hold
        /// still stands. If it ended meanwhile (expired, or the reader moved),
        /// the page PDFKit shows is the reader's: the view model takes it, so
        /// the chrome and saves never keep the held page while another shows.
        func applyCorrection(to page: PDFPage, placed: Int, in pdfView: PDFView?) {
            guard let pdfView, let viewModel else { return }
            if viewModel.heldPlacementPage == placed {
                pdfView.go(to: page)
            } else if let current = pdfView.currentPage, let document = pdfView.document {
                let index = document.index(for: current)
                if index != NSNotFound { viewModel.pageDidChange(to: index) }
            }
        }

        /// Task 0159: notes an internal link under a touch as it begins, before
        /// PDFKit's own recognizers can follow it and change the layout.
        func noteLinkTouch(_ touch: UITouch) {
            guard let pdfView else { return }
            noteTouch(at: touch.location(in: pdfView))
        }

        /// A touch beginning at `location` (in `pdfView` coordinates).
        func noteTouch(at location: CGPoint) {
            guard let pdfView, let document = pdfView.document,
                  let page = pdfView.page(for: location, nearest: false),
                  let annotation = page.annotation(at: pdfView.convert(location, to: page)) else { return }
            // Task 0165: PDFKit may follow it (a GoTo link, or a named page
            // action such as Next Page): its page is then the reader's.
            if Self.movesPage(annotation) { viewModel?.readerMovedPage() }
            guard let link = Self.internalLink(annotation, on: page, in: document) else { return }
            linkTracker.linkTouched(onPage: link.fromPage, at: CACurrentMediaTime())
            observeLinkTouchGestures()
        }

        /// Task 0165 review: whether PDFKit moves the page when this annotation
        /// is tapped: an internal link or a named page-navigation action.
        static func movesPage(_ annotation: PDFAnnotation) -> Bool {
            if annotation.action is PDFActionGoTo || annotation.destination != nil { return true }
            guard let named = annotation.action as? PDFActionNamed else { return false }
            switch named.name {
            case .nextPage, .previousPage, .firstPage, .lastPage, .goToPage, .goBack, .goForward:
                return true
            default:
                return false
            }
        }

        /// Task 0160: the scroll view whose pan and pinch end a link touch.
        private weak var linkGestureScrollView: UIScrollView?

        /// Task 0160: a link touch that becomes a drag or pinch is scrolling,
        /// not a link tap. Watches the PDF scroll view's own recognizers.
        private func observeLinkTouchGestures() {
            guard let pdfView, let scrollView = Self.scrollView(in: pdfView),
                  scrollView !== linkGestureScrollView else { return }
            linkGestureScrollView = scrollView
            scrollView.panGestureRecognizer.addTarget(self, action: #selector(scrollGestureChanged(_:)))
            scrollView.pinchGestureRecognizer?.addTarget(self, action: #selector(scrollGestureChanged(_:)))
        }

        @objc func scrollGestureChanged(_ gesture: UIGestureRecognizer) {
            guard gesture.state == .began else { return }
            linkTracker.gestureBegan()
            // Task 0165: the reader scrolls or zooms: PDFKit's page is theirs.
            viewModel?.readerMovedPage()
        }

        @objc func selectionDidChange(_ notification: Notification) {
            // Skip posting the text selection notification when a search highlight
            // is being programmatically applied (Issue 2 — avoids opening the menu).
            guard !isSearchHighlighting else { return }
            guard pdfView?.currentSelection?.string?.isEmpty == false else {
                NotificationCenter.default.post(name: .readerSelectionPopoverCancelled, object: nil)
                return
            }
            observeScrolling()
            publishSelection()
        }

        private func observeScrolling() {
            guard let pdfView, let scrollView = Self.scrollView(in: pdfView),
                  scrollView !== observedScrollView else { return }
            observedScrollView = scrollView
            scrollObservation = scrollView.observe(\.contentOffset, options: [.old, .new]) { [weak self] _, change in
                guard change.oldValue != change.newValue else { return }
                MainActor.assumeIsolated { self?.selectionDidScroll() }
            }
        }

        /// Re-posts the selection so an open menu follows it. A closed menu
        /// stays closed, and the search highlight never has one.
        func selectionDidScroll() {
            guard isSelectionMenuActive, clearSearchWorkItem == nil else { return }
            publishSelection()
        }

        private static func scrollView(in view: UIView) -> UIScrollView? {
            for subview in view.subviews {
                if let found = subview as? UIScrollView ?? scrollView(in: subview) { return found }
            }
            return nil
        }

        /// Posts `.readerTextSelected` for the current selection, if any.
        private func publishSelection() {
            guard let pdfView,
                  let selection = pdfView.currentSelection,
                  let selectedText = selection.string,
                  !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let document = pdfView.document else {
                return
            }

            // Get selection lines. A selection across a page break is anchored to the
            // page it starts on only (task 0233): rects of the next page would be drawn
            // at the wrong place on it.
            var lines: [PDFAnnotationBridge.SelectionLine] = []
            // Bounds of every selected line in window space, for menu placement.
            var windowBounds = CGRect.null

            for lineSelection in selection.selectionsByLine() {
                for page in lineSelection.pages {
                    lines.append(PDFAnnotationBridge.SelectionLine(
                        pageIndex: document.index(for: page),
                        bounds: lineSelection.bounds(for: page),
                        text: lineSelection.string ?? ""
                    ))
                }
            }

            guard let firstPage = PDFAnnotationBridge.firstPageLines(lines),
                  let page = document.page(at: firstPage.pageIndex),
                  !firstPage.rects.isEmpty else {
                return
            }
            for rect in firstPage.rects {
                windowBounds = windowBounds.union(
                    pdfView.convert(pdfView.convert(rect, from: page), to: nil)
                )
            }
            let pageIndex = firstPage.pageIndex
            let text = (firstPage.text?.isEmpty == false ? firstPage.text : nil) ?? selectedText

            let event = PDFAnnotationBridge.makeSelectionEvent(
                selectedText: text,
                pageIndex: pageIndex,
                viewRects: firstPage.rects,
                pageBounds: page.bounds(for: .mediaBox),
                sourceRect: windowBounds
            )

            NotificationCenter.default.post(
                name: .readerTextSelected,
                object: event
            )
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            handleTap(at: gesture.location(in: pdfView ?? UIView()), now: CACurrentMediaTime())
        }

        /// The tap at `location` (in `pdfView` coordinates). Split from the
        /// gesture handler so tests drive the same path with a known point.
        func handleTap(at location: CGPoint, now: CFTimeInterval) {
            // Gate tap on no active selection to avoid clearing selection
            if let pdfView, pdfView.currentSelection != nil {
                return
            }

            // Task 0159: PDFKit follows an internal link on its own (recorded
            // from `pageDidChange`); the tap does not also toggle the chrome.
            if linkTracker.suppressesTap(at: now) { return }

            // Task 0166: a teammate's badge is that teammate's, even where it sits
            // over shared text or near your own highlight. Resolved before the
            // overlap list and your highlight's tolerance band can claim the tap.
            if let pdfView, let renderer = teammateRenderer,
               let page = pdfView.page(for: location, nearest: false),
               let hit = renderer.badgeHit(atPagePoint: pdfView.convert(location, to: page), onPage: page) {
                NotificationCenter.default.post(
                    name: .teammateAnnotationTapped,
                    object: TeammateAnnotationTapEvent(annotationId: hit.id, sourceRect: pdfView.convert(hit.rect, from: page)))
                return
            }

            // Feature #64 WI-7: check whether the tap hit an existing
            // highlight annotation before the chrome-toggle path. If it did,
            // post `.readerHighlightTapped` (which the unified highlight-action
            // popover observes via `HighlightPopoverModifier`) and DO NOT fire
            // `.readerContentTapped`. WI-7 removed feature #53's long-press
            // delete `UIMenu` and feature #55's read-only note preview — a tap
            // now opens the unified popover.
            // Task 0164: more than one annotation at the point (yours and/or
            // teammates') opens one popover listing every one of them.
            if postOverlapIfAny(at: location) { return }

            if let event = resolveHighlightTapEvent(at: location) {
                NotificationCenter.default.post(
                    name: .readerHighlightTapped, object: event
                )
                return
            }

            // Task 0099: a teammate's highlight. Checked after the user's own, so an
            // overlap keeps the user's own menu. Read-only card, no chrome toggle.
            if let pdfView, let renderer = teammateRenderer,
               let page = pdfView.page(for: location, nearest: false),
               let hit = renderer.annotationId(atPagePoint: pdfView.convert(location, to: page), onPage: page) {
                NotificationCenter.default.post(
                    name: .teammateAnnotationTapped,
                    object: TeammateAnnotationTapEvent(annotationId: hit.id, sourceRect: pdfView.convert(hit.rect, from: page)))
                return
            }

            // Bug #239 — route the content-tap through the tap-zone router
            // so side-zone taps in Paged layout fire `.readerNextPage` /
            // `.readerPreviousPage` (the producer feature #54 WI-3 deleted).
            // In Scroll layout (or nil), the router collapses to
            // `.readerContentTapped` — the legacy chrome-toggle behavior.
            if let pdfView {
                // Task 0244: a tap in the edge strip is a grip, not a turn or a chrome toggle.
                if ReaderTapZoneRouter.swallowsEdgeTap(
                    x: location.x, y: location.y,
                    totalWidth: pdfView.bounds.width, totalHeight: pdfView.bounds.height) { return }
                if pdfView.bounds.width > 0, pdfView.bounds.height > 0 {
                    PositionTrace.noteTouch(x: location.x / pdfView.bounds.width, y: location.y / pdfView.bounds.height)
                }
                ReaderTapZoneRouter.dispatch(
                    x: location.x,
                    totalWidth: pdfView.bounds.width,
                    layout: pagedLayout,
                    readerToken: readerToken
                )
            } else {
                NotificationCenter.default.post(
                    name: .readerContentTapped, object: nil, userInfo: ReaderEventSource.userInfo(readerToken))
            }
        }

        /// Task 0164: posts `.annotationOverlapTapped` when two or more annotations
        /// (own and teammate) sit under `location`. False leaves the tap to the
        /// single-annotation paths.
        private func postOverlapIfAny(at location: CGPoint) -> Bool {
            guard let pdfView, let page = pdfView.page(for: location, nearest: false) else { return false }
            let point = pdfView.convert(location, to: page)
            let ownIds = highlightRenderer.map {
                PDFHighlightTapResolver.allHighlightIDs(atPagePoint: point, onPage: page, annotationMap: $0.annotationMap)
            } ?? []
            let teamIds = teammateRenderer?.annotationIds(atPagePoint: point, onPage: page) ?? []
            guard ownIds.count + teamIds.count > 1 else { return false }
            let own = ownIds.compactMap { highlightRenderer?.records[$0] }
            let displays = teamIds.compactMap { id in teammateRenderer?.displays.first { $0.id == id } }
            let pageName = document(page: page)
            let candidates = own.map { AnnotationOverlap.candidate(own: $0, location: pageName) }
                + displays.map { AnnotationOverlap.candidate(teammate: $0, location: pageName) }
            let refs = AnnotationOverlap.order(candidates).map(\.ref)
            let entries = AnnotationOverlap.entries(for: refs, own: own, teammates: displays)
            guard entries.count > 1 else { return false }
            var rect = pdfView.convert(CGRect(origin: point, size: .zero), from: page)
            rect = rect.insetBy(dx: -8, dy: -8)
            NotificationCenter.default.post(
                name: .annotationOverlapTapped,
                object: AnnotationOverlapEvent(entries: entries, sourceRect: rect))
            return true
        }

        private func document(page: PDFPage) -> String? {
            guard let doc = page.document else { return nil }
            let index = doc.index(for: page)
            return index == NSNotFound ? nil : "page-\(index)"
        }

        /// Task 0159: the internal link annotation under a point (a GoTo action
        /// or a destination), as the page it is on and the page it goes to.
        static func internalLink(at location: CGPoint, in pdfView: PDFView) -> PDFLinkJump? {
            guard let document = pdfView.document,
                  let page = pdfView.page(for: location, nearest: false),
                  let annotation = page.annotation(at: pdfView.convert(location, to: page)) else { return nil }
            return internalLink(annotation, on: page, in: document)
        }

        /// The jump an annotation's internal link makes: a GoTo action's
        /// destination, else the annotation's own destination. Nil for any
        /// other annotation (URL links, highlights).
        static func internalLink(_ annotation: PDFAnnotation, on page: PDFPage, in document: PDFDocument) -> PDFLinkJump? {
            guard let destination = (annotation.action as? PDFActionGoTo)?.destination ?? annotation.destination,
                  let target = destination.page else { return nil }
            let from = document.index(for: page), to = document.index(for: target)
            guard from != NSNotFound, to != NSNotFound else { return nil }
            return PDFLinkJump(fromPage: from, toPage: to)
        }

        /// Resolves a point in `pdfView` coordinates to a `ReaderHighlightTapEvent`
        /// when it lands on a persisted highlight annotation — the hit-test
        /// `handleTap` uses to post `.readerHighlightTapped` (the unified
        /// popover's trigger). Returns nil on a miss.
        private func resolveHighlightTapEvent(at location: CGPoint) -> ReaderHighlightTapEvent? {
            guard let pdfView,
                  let renderer = highlightRenderer,
                  !renderer.annotationMap.isEmpty,
                  let page = pdfView.page(for: location, nearest: false)
            else { return nil }
            let pagePoint = pdfView.convert(location, to: page)
            // Bug #287 / GH #1268: tolerance-aware hit-test — a near-miss
            // within slop of a thin highlight annotation resolves (and is
            // absorbed) instead of falling through to the page-turn router.
            guard let highlightID = PDFHighlightTapResolver.resolveHighlightIDWithTolerance(
                atPagePoint: pagePoint,
                onPage: page,
                annotationMap: renderer.annotationMap
            ) else { return nil }
            // Screen rect for popover anchoring: prefer the annotation whose
            // exact bounds contain the point; on a slop-only hit (the tap
            // landed just outside the glyph), anchor to the nearest annotation
            // of the resolved highlight on this page so the popover still has
            // a sensible source rect.
            var sourceRect: CGRect = .zero
            if let annotations = renderer.annotationMap[highlightID] {
                let onPage = annotations.filter { $0.page === page }
                let anchor = onPage.first(where: { $0.bounds.contains(pagePoint) })
                    ?? onPage.min(by: { lhs, rhs in
                        let dl = hypot(lhs.bounds.midX - pagePoint.x,
                                       lhs.bounds.midY - pagePoint.y)
                        let dr = hypot(rhs.bounds.midX - pagePoint.x,
                                       rhs.bounds.midY - pagePoint.y)
                        return dl < dr
                    })
                if let anchor {
                    sourceRect = pdfView.convert(anchor.bounds, from: page)
                }
            }
            return ReaderHighlightTapEvent(highlightID: highlightID, sourceRect: sourceRect)
        }

        // Bug #32: allow the chrome-toggle tap to fire alongside PDFView's
        // internal gestures. Feature #64 WI-7 removed the highlight
        // long-press recognizer (the unified popover is tap-triggered), so
        // the tap is the only recognizer this coordinator owns — it always
        // recognizes simultaneously with PDFKit's gestures.
        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch
        ) -> Bool {
            MainActor.assumeIsolated { noteLinkTouch(touch) }
            return true
        }

        deinit {
            MainActor.assumeIsolated {
                clearSearchWorkItem?.cancel()
                clearSearchWorkItem = nil
            }
            NotificationCenter.default.removeObserver(self)
        }
    }
}

/// PDFKit's own edit menu would sit on top of the selection menu.
private final class SelectionMenuSuppressingPDFView: PDFView {
    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context else { return }
        for menu in [UIMenu.Identifier.standardEdit, .lookup, .learn, .replace, .share] {
            builder.remove(menu: menu)
        }
    }
}
#endif
