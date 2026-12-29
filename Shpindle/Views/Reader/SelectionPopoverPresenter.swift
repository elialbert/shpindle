// Purpose: Feature #60 WI-7c1 — SwiftUI infrastructure for presenting
// `SelectionPopoverView` (WI-7a) in response to a long-press
// selection. Sits between the reader bridges (TXT non-chunked /
// TXT chunked / MD / EPUB) — which will post
// `.readerSelectionPopoverRequested` in WI-7c2..7c5 — and the
// `SelectionPopoverActionRouter` (WI-7b) that dispatches tapped
// actions to the existing `.readerHighlightRequested` /
// `.readerAnnotationRequested` / `.readerTranslateRequested`
// notification surface.
//
// **WI-7c1 ships infrastructure only.** No production bridge has
// been swapped to post `.readerSelectionPopoverRequested` yet.
// WI-7c2..7c5 land the per-bridge swap.
//
// **Why parse + post helpers in a small enum**: bridges have a single
// typed entry point
// (`post(selection:on:requestToken:)`) and observers have a single
// typed read point (`payload(from:)`). Keeps the wire format local
// to the presenter and trivially unit-testable without SwiftUI /
// sheet lifecycle integration.
//
// **WI-7c5a**: the notification `object` is a typed
// `SelectionPopoverRequestPayload` (selection + optional
// `requestToken`), not a bare `TextSelectionInfo`. The token lets
// EPUB (WI-7c5b) round-trip a non-UTF-16 selection identity.
// `payload(from:)` still decodes a legacy bare `TextSelectionInfo`
// as a tokenless payload, so the change is not a flag-day break.
//
// @coordinates-with: SelectionPopoverView.swift,
//   SelectionPopoverActionRouter.swift,
//   ReaderNotifications.swift (.readerSelectionPopoverRequested)

#if canImport(UIKit)
import OSLog
import QuartzCore
import SwiftUI

// MARK: - Request payload (wire format — WI-7c5a)

/// Typed payload carried as `notification.object` on
/// `.readerSelectionPopoverRequested`. Bundles the long-press
/// `selection` with an optional `requestToken`.
///
/// **Why the token**: TXT / MD / chunked all anchor a selection by
/// UTF-16 offsets (`TextSelectionInfo.startUTF16` / `.endUTF16`), so
/// the selection *is* its own identity. EPUB (WI-7c5b) anchors by a
/// DOM-path `EPUBSerializedRange` that `TextSelectionInfo` cannot
/// carry — so the EPUB container mints a `UUID` per selection,
/// stashes the real `ReaderSelectionEvent` under it, and posts the
/// token here. The token round-trips through
/// `SelectionPopoverActionRouter` into the action notification's
/// `userInfo`, letting the EPUB consumer resolve which cached
/// selection an action belongs to. TXT / MD / chunked leave it
/// `nil`; the token is dormant for them.
struct SelectionPopoverRequestPayload: Equatable, Sendable {
    let selection: TextSelectionInfo
    let requestToken: UUID?
    /// The selection's bounds in window space; the menu is placed clear of it.
    var selectionRect: CGRect? = nil
}

// MARK: - Request helper (wire format)

/// Pure-logic helpers for posting / parsing the
/// `.readerSelectionPopoverRequested` notification. Lets bridges
/// (the producer) and the presenter modifier (the consumer) agree
/// on a single typed entry point without re-introspecting
/// `Notification.object` everywhere.
@MainActor
enum SelectionPopoverRequest {

    /// Post a `.readerSelectionPopoverRequested` notification carrying
    /// a `SelectionPopoverRequestPayload` as `notification.object`.
    /// Bridges call this immediately after their UIKit selection
    /// finalises (and before they would have built the legacy
    /// `UIMenu`). `requestToken` defaults to `nil` — only EPUB
    /// (WI-7c5b) supplies one.
    static func post(
        selection: TextSelectionInfo,
        on notificationCenter: NotificationCenter = .default,
        requestToken: UUID? = nil,
        selectionRect: CGRect? = nil
    ) {
        let payload = SelectionPopoverRequestPayload(
            selection: selection,
            requestToken: requestToken,
            selectionRect: selectionRect
        )
        notificationCenter.post(
            name: .readerSelectionPopoverRequested,
            object: payload
        )
    }

    /// Extract the `SelectionPopoverRequestPayload` from a
    /// notification. Migration-safe: a producer that still posts a
    /// bare `TextSelectionInfo` (the pre-WI-7c5a wire shape) decodes
    /// as a tokenless payload. Returns nil if `notification.object`
    /// is neither shape — defensive against a bridge mis-posting
    /// during development, not a runtime error.
    ///
    /// `nonisolated`: a pure parse over `Sendable` inputs/outputs
    /// (`SelectionPopoverRequestPayload` + `TextSelectionInfo` are
    /// both `Sendable`). It must be callable from a synchronous
    /// `NotificationCenter` observer closure — a non-isolated
    /// `@Sendable` context — without "sending `note` risks data
    /// races". The enclosing enum stays `@MainActor` for `post`,
    /// whose callers are all main-actor bridges.
    nonisolated static func payload(from notification: Notification) -> SelectionPopoverRequestPayload? {
        if let payload = notification.object as? SelectionPopoverRequestPayload {
            return payload
        }
        if let selection = notification.object as? TextSelectionInfo {
            return SelectionPopoverRequestPayload(selection: selection, requestToken: nil)
        }
        return nil
    }
}

// MARK: - Dismiss policy (Codex Gate 4 round 1, Medium)

/// Pure-logic helper that decides whether the sheet should dismiss
/// after a router result. Extracted so the contract can be unit-
/// tested without SwiftUI sheet lifecycle integration.
@MainActor
enum SelectionPopoverDismissPolicy {

    /// What value `pending` should take after `router.route(...)`
    /// returns `result`. `nil` clears the sheet (dispatched);
    /// returning the same `currentPayload` keeps it open
    /// (deferred — an action with no production pipeline yet must not
    /// auto-dismiss and silently swallow the tap).
    static func nextPending(
        after result: SelectionPopoverActionRouter.Result,
        currentPayload: SelectionPopoverRequestPayload
    ) -> SelectionPopoverRequestPayload? {
        switch result {
        case .dispatched, .copied:
            return nil
        case .deferredNotYetWired:
            return currentPayload
        }
    }
}

// MARK: - Outside-tap grace (Bug #351)

/// Pure-logic helper deciding whether an outside tap should dismiss the
/// card. Extracted so the grace contract is unit-testable without the
/// SwiftUI gesture lifecycle.
///
/// Bug #351: the #338 outside-tap dismissal is a simultaneous
/// `SpatialTapGesture` that fires on tap-up. The finger-up that COMPLETES
/// a word selection lands on the text — outside the bottom-anchored card —
/// so a quick release is recognised as an outside tap and dismisses the
/// card the instant it appears. (A lingering touch exceeds the tap
/// recogniser's threshold, never fires `onEnded`, and so the card
/// survives — which is the user-observed "only stays if the finger
/// lingers".) The grace window ignores any outside tap arriving within
/// `presentGrace` of the card being presented: that tap is the
/// selection's own release, not a deliberate dismissal. A genuine later
/// dismiss tap lands after the grace and still closes the card.
@MainActor
enum SelectionPopoverOutsideTapPolicy {

    /// How long after the card is presented an outside tap is treated as
    /// the selection's own release rather than a dismissal. Long enough
    /// to cover an instant finger-up after selection; short enough that a
    /// deliberate dismiss tap feels responsive.
    static let presentGrace: TimeInterval = 0.35

    /// Whether an outside tap at `tapTime` should dismiss a card
    /// presented at `presentedAt`. `false` within the grace window; a
    /// `nil` present-time falls back to dismissing (no grace to apply).
    static func shouldDismiss(
        presentedAt: Date?,
        tapTime: Date,
        grace: TimeInterval = presentGrace
    ) -> Bool {
        guard let presentedAt else { return true }
        return tapTime.timeIntervalSince(presentedAt) >= grace
    }
}

// MARK: - Selection menu timing (task 0090)

/// Feeds `SelectionMenuTiming` from the presenter and writes one
/// `selectionMenu` sample per shown menu (performance log + Copy Logs).
/// A reference type so updating it never re-renders the presenter.
@MainActor
final class SelectionMenuTrace {
    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "SelectionMenu")

    private var timing: SelectionMenuTiming?
    private var performance: ReaderPerformance?
    private var touchDownAt: Double?
    private var touchUpAt: Double?
    /// Task 0184: a request while the menu is up only moves it (no new sample).
    private var isMenuShown = false

    /// A sample is waiting for its menu to show.
    var isTiming: Bool { timing != nil }

    func touchBegan(at time: Double = CACurrentMediaTime()) {
        // The touch hides the menu now; SwiftUI reports it a pass later.
        isMenuShown = false
        touchDownAt = time
        touchUpAt = nil
    }

    func touchEnded(at time: Double = CACurrentMediaTime()) {
        touchUpAt = time
        timing?.touchEnded(at: time)
    }

    /// A menu request arrived for the reader's selection.
    func requested(at time: Double = CACurrentMediaTime()) {
        guard !isMenuShown else { return }
        if timing != nil {
            timing?.requested()
            return
        }
        timing = SelectionMenuTiming(requestAt: time, touchDownAt: touchDownAt, touchUpAt: touchUpAt)
        performance = ReaderPerformance(.selectionMenu, includesBook: false)
    }

    /// The menu became visible; finishes the sample.
    func shown(at time: Double = CACurrentMediaTime()) {
        isMenuShown = true
        guard let timing, let performance else { return }
        let metrics = timing.metrics(shownAt: time)
        performance.record(metrics)
        performance.finish()
        let line = metrics.sorted { $0.key < $1.key }
            .map { "\($0.key)=\(Int($0.value.rounded()))" }.joined(separator: " ")
        Self.logger.notice("selectionMenu \(line, privacy: .public)")
        self.timing = nil
        self.performance = nil
    }

    /// The menu is no longer on screen (finger down, closed, or an action).
    func hidden() { isMenuShown = false }

    /// The selection went away before its menu showed.
    func cancel() {
        isMenuShown = false
        performance?.finish(completed: false)
        timing = nil
        performance = nil
    }
}

// MARK: - SwiftUI presenter modifier

/// Observes `.readerSelectionPopoverRequested` and floats
/// `SelectionPopoverView` next to the selection (`SelectionMenuPlacement`),
/// hidden while a finger is down and shown the moment it lifts
/// (`SelectionMenuState`). Tapped actions route through
/// `SelectionPopoverActionRouter`.
private struct SelectionPopoverPresenterModifier: ViewModifier {
    let theme: ReaderThemeV2
    let actions: [SelectionPopoverActionRow]
    /// Top (window space) of a bar over the bottom of the reader, if any.
    let bottomObstructionTop: CGFloat?
    /// Called when the user closes the card WITHOUT an action (close button or
    /// tap-outside). Task 0010: NOT called after a dispatched action — the
    /// action observers (`.onReceive`) run after the action closure, so
    /// clearing then would drop the token before they resolve it.
    let onDismiss: (() -> Void)?
    /// Called when the card closes because the reader's selection went away.
    let onSelectionLost: (() -> Void)?
    /// Called when a request is dropped because it is a late one for a
    /// selection the user just closed (task 0194).
    let onRequestIgnored: (() -> Void)?
    /// Called after Copy, Look Up or Translate, which are finished with the
    /// text, so the host can drop its selection.
    let onSelectionUsed: (() -> Void)?

    @State private var pending: SelectionPopoverRequestPayload?
    @State private var menu = SelectionMenuState()
    @State private var cardSize: CGSize = .zero
    @State private var containerFrame: CGRect = .zero
    @State private var safeFrame: CGRect = .null
    /// Bug #351: when the card was presented, so the outside-tap
    /// dismissal can ignore the selection's own terminal finger-up.
    @State private var presentedAt: Date?
    /// Non-nil while the "Copied" confirmation is up.
    @State private var copyConfirmation: UUID?
    /// Task 0090: times each selection's wait for its menu.
    @State private var trace = SelectionMenuTrace()

    private var isCardShown: Bool {
        pending != nil && menu.isMenuVisible && cardSize != .zero && containerFrame != .zero
    }

    /// Where the card goes, in global (window) space.
    private var cardFrame: CGRect {
        SelectionMenuPlacement.frame(
            selection: pending?.selectionRect,
            cardSize: cardSize,
            bounds: SelectionMenuPlacement.visibleBounds(
                container: containerFrame,
                safe: safeFrame,
                bottomObstructionTop: bottomObstructionTop
            )
        )
    }

    /// A touch or tap here belongs to the card, not to the reader.
    private func isOnCard(_ point: CGPoint) -> Bool {
        isCardShown && cardFrame.contains(point)
    }

    func body(content: Content) -> some View {
        content
            // Bug #338: a SIMULTANEOUS tap observes outside taps without
            // claiming them, so handle drags and scrolling reach the reader.
            .simultaneousGesture(SpatialTapGesture(coordinateSpace: .global).onEnded { value in
                guard pending != nil, !isOnCard(value.location) else { return }
                guard SelectionPopoverOutsideTapPolicy.shouldDismiss(
                    presentedAt: presentedAt, tapTime: Date()
                ) else { return }
                dismiss()
            })
            .background(
                SelectionTouchObserver(
                    ignores: { isOnCard($0) },
                    onTouchBegan: { trace.touchBegan(); menu.touchBegan() },
                    onTouchEnded: { trace.touchEnded(); menu.touchEnded() },
                    onSafeFrame: { safeFrame = $0 }
                )
            )
            .onReceive(
                NotificationCenter.default.publisher(for: .readerSelectionPopoverRequested)
            ) { note in
                guard let payload = SelectionPopoverRequest.payload(from: note) else { return }
                guard menu.acceptsRequest(
                    for: payload.selection.selectedText, at: CACurrentMediaTime()
                ) else {
                    // A late request for a selection just closed: the host's
                    // token for it must not stay live (PDF's menu-active flag).
                    onRequestIgnored?()
                    return
                }
                trace.requested()
                pending = payload
                copyConfirmation = nil
                presentedAt = Date()
                // Bug #338: while the card is up, the reader's tap grammar is
                // suppressed so the eventual outside tap is a PURE dismissal.
                ReaderTapZoneRouter.selectionPopoverVisible = true
            }
            // The reader's selection went away on its own.
            .onReceive(
                NotificationCenter.default.publisher(for: .readerSelectionPopoverCancelled)
            ) { _ in
                menu.selectionCleared()
                if pending != nil { close(then: onSelectionLost) }
            }
            .overlay {
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        Color.clear.allowsHitTesting(false)
                        if let payload = pending {
                            floatingCard(payload, containerWidth: proxy.size.width)
                        }
                    }
                    .onAppear { containerFrame = proxy.frame(in: .global) }
                    .onChange(of: proxy.frame(in: .global)) { _, frame in containerFrame = frame }
                }
            }
            .overlay(alignment: .bottom) {
                if copyConfirmation != nil {
                    copiedToast
                }
            }
            .onChange(of: isCardShown) { _, shown in
                if shown { trace.shown() } else { trace.hidden() }
            }
            .animation(.easeOut(duration: 0.15), value: isCardShown)
            .animation(.easeOut(duration: 0.2), value: copyConfirmation)
            .task(id: copyConfirmation) {
                guard copyConfirmation != nil else { return }
                try? await Task.sleep(for: .seconds(1.4))
                guard !Task.isCancelled else { return }
                copyConfirmation = nil
            }
            // Codex round-3 Medium: if the reader unmounts while the popover
            // is visible, the global suppression must not leak into the next
            // reader session. Unconditional reset — no grace.
            .onDisappear {
                if pending != nil {
                    ReaderTapZoneRouter.selectionPopoverVisible = false
                    ReaderTapZoneRouter.dismissGraceDeadline = .distantPast
                }
            }
    }

    /// Kept mounted while hidden so its size is known before it is shown.
    private func floatingCard(
        _ payload: SelectionPopoverRequestPayload, containerWidth: CGFloat
    ) -> some View {
        SelectionPopoverView(
            selectionText: payload.selection.selectedText,
            theme: theme,
            actions: actions,
            onAction: { perform($0, payload: payload) },
            onClose: { dismiss() }
        )
        .lowLightDimmed(.multiply, isActive: theme.supportsLowLight)
        .frame(width: SelectionMenuPlacement.cardWidth(containerWidth: containerWidth))
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { cardSize = proxy.size }
                    .onChange(of: proxy.size) { _, size in cardSize = size }
            }
        )
        .offset(
            x: cardFrame.minX - containerFrame.minX,
            y: cardFrame.minY - containerFrame.minY
        )
        .opacity(isCardShown ? 1 : 0)
        .allowsHitTesting(isCardShown)
        .accessibilityHidden(!isCardShown)
    }

    private var copiedToast: some View {
        Label("Copied", systemImage: "checkmark")
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .padding(.bottom, SelectionMenuPlacement.fallbackBottomInset)
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityIdentifier("selectionCopiedToast")
    }

    private func perform(_ action: SelectionPopoverAction, payload: SelectionPopoverRequestPayload) {
        let result = SelectionPopoverActionRouter.route(action: action, payload: payload)
        let next = SelectionPopoverDismissPolicy.nextPending(
            after: result,
            currentPayload: payload
        )
        pending = next
        // Codex round-3 High: a dispatched action drops the tap-grammar
        // suppression with NO dismissal grace.
        //
        // Task 0010: do NOT fire `onDismiss` here. The hosts' action observers
        // are SwiftUI `.onReceive`s, which run AFTER this closure returns;
        // `onDismiss` clears the Readium token cache they resolve from.
        if next == nil {
            ReaderTapZoneRouter.selectionPopoverVisible = false
            trace.hidden()
            menu.dismissed(selection: payload.selection.selectedText, at: CACurrentMediaTime())
        }
        if result == .copied {
            copyConfirmation = UUID()
            UIAccessibility.post(notification: .announcement, argument: "Copied")
        }
        // These carry their text with them; Highlight and Note still need the
        // selection when their observers run.
        switch action {
        case .copy, .lookUp, .translate: onSelectionUsed?()
        case .highlight, .note, .read: break
        }
    }

    /// The user closed the popover without an action.
    private func dismiss() {
        menu.dismissed(selection: pending?.selection.selectedText, at: CACurrentMediaTime())
        close(then: onDismiss)
    }

    private func close(then notify: (() -> Void)?) {
        trace.cancel()
        pending = nil
        presentedAt = nil
        releaseTapSuppression()
        notify?()
    }

    /// Drops the popover-visible tap suppression, arming a short one-shot
    /// grace so the dismissing tap itself — whose bridge-side report arrives
    /// asynchronously AFTER this gesture — is also swallowed.
    private func releaseTapSuppression() {
        ReaderTapZoneRouter.selectionPopoverVisible = false
        ReaderTapZoneRouter.dismissGraceDeadline = Date().addingTimeInterval(0.4)
    }
}

extension View {
    /// Attaches the selection menu to a reader container. `onDismiss` fires
    /// when the user closes it without an action (close / tap-outside), never
    /// after a dispatched action. `onSelectionLost` fires when the selection
    /// went away on its own. `onRequestIgnored` fires when a request is dropped
    /// as a late one for a selection the user just closed. `onSelectionUsed` fires after Copy, Look Up and
    /// Translate.
    func selectionPopoverPresenter(
        theme: ReaderThemeV2,
        actions: [SelectionPopoverActionRow] = SelectionPopoverActionRow.menu(readAloud: true),
        bottomObstructionTop: CGFloat? = nil,
        onDismiss: (() -> Void)? = nil,
        onSelectionLost: (() -> Void)? = nil,
        onRequestIgnored: (() -> Void)? = nil,
        onSelectionUsed: (() -> Void)? = nil
    ) -> some View {
        modifier(SelectionPopoverPresenterModifier(
            theme: theme, actions: actions, bottomObstructionTop: bottomObstructionTop,
            onDismiss: onDismiss, onSelectionLost: onSelectionLost,
            onRequestIgnored: onRequestIgnored, onSelectionUsed: onSelectionUsed
        ))
    }
}
#endif
