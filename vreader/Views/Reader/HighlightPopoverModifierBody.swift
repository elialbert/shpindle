// Purpose: Feature #64 WI-4 / Task 0014 — `HighlightPopoverModifier`, the
// SwiftUI `ViewModifier` driving the unified highlight-action popover. Bridges
// `HighlightPopoverViewModel` (async lookup) and `HighlightPopoverActionRouter`
// (interaction state), drives `HighlightPopoverPresenting` / `.sheet`, and
// coordinates `ReaderTapZoneRouter.highlightPopoverVisible` + dismiss grace.
//
// @coordinates-with: HighlightPopoverModifier.swift, HighlightPopoverViewModel.swift,
//   HighlightPopoverActionRouter.swift, HighlightActionCardView.swift,
//   HighlightPopoverPresenter.swift, ReaderTapZoneRouter.swift

#if canImport(UIKit)
import SwiftUI
import SwiftData
import UIKit

// MARK: - Surface coordinator (sheet ↔ card routing)

/// Coordinates the two popover presentation surfaces (anchored UIKit card vs
/// SwiftUI bottom sheet) and the post-dismiss share-sheet handoff. Extracted
/// as an `@Observable @MainActor` class so surface transitions — notably
/// sheet → card when deleting or shortening a >6-line note — are unit-testable
/// without SwiftUI render scaffolding.
@Observable
@MainActor
final class HighlightPopoverSurfaceCoordinator {
    /// Drives the SwiftUI `.sheet` form. `nil` ⇒ no sheet.
    var sheetContent: HighlightPopoverContent?
    /// Drives the share `.sheet(item:)`. Set only AFTER the popover surface
    /// finishes dismissing, so two modals never stack (R2-F7).
    var shareItem: HighlightShareItem?

    private let viewModel: HighlightPopoverViewModel
    private let router: HighlightPopoverActionRouter
    private let cardPresenter: any HighlightPopoverPresenting
    private let hostViewProvider: () -> UIView?
    private let isVoiceOverRunning: () -> Bool

    /// Action to run from the popover-sheet's real `onDismiss` (share follow-up).
    private var pendingPostSheetDismiss: (@MainActor () -> Void)?
    /// True while `sheetContent` has been cleared to transition from `.sheet`
    /// to `.card` (e.g. after deleting or shortening a >6-line note).
    /// `sheetDidDismiss` completes the card presentation instead of tearing
    /// down the router and view model.
    private var isTransitioningFromSheet = false

    init(
        viewModel: HighlightPopoverViewModel,
        router: HighlightPopoverActionRouter,
        cardPresenter: any HighlightPopoverPresenting,
        hostViewProvider: @escaping () -> UIView?,
        isVoiceOverRunning: @escaping () -> Bool = { UIAccessibility.isVoiceOverRunning }
    ) {
        self.viewModel = viewModel
        self.router = router
        self.cardPresenter = cardPresenter
        self.hostViewProvider = hostViewProvider
        self.isVoiceOverRunning = isVoiceOverRunning
    }

    /// Routes `router.content` to the anchored card or the sheet. `nil` tears
    /// down whichever surface is up and presents any pending share sheet from
    /// the real dismissal completion (R2-F7).
    func routePresentation(theme: ReaderThemeV2) {
        guard let content = router.content else {
            // Task 0079: the router can clear itself (Copy, Share, delete...)
            // without going through `dismissEverything`. Keep the view model in
            // step, else the next tap on the same highlight republishes an equal
            // `presented`, `onChange` never fires, and the menu never returns.
            if viewModel.presented != nil { viewModel.dismiss() }
            releaseHighlightTapSuppression()
            tearDownSurfaces { [weak self] in
                guard let self else { return }
                if let text = self.router.pendingShareText {
                    self.router.clearPendingShare()
                    self.shareItem = HighlightShareItem(text: text)
                }
            }
            return
        }
        ReaderTapZoneRouter.highlightPopoverVisible = true
        let host = hostViewProvider()
        switch resolvedForm(for: content, hasHostView: host != nil) {
        case .sheet:
            if isTransitioningFromSheet {
                // Old sheet is still mid-dismissal; `sheetDidDismiss` will
                // re-route once the dismissal finishes.
                return
            }
            cardPresenter.dismissCard { [weak self] in
                guard let self,
                      let current = self.router.content,
                      current.id == content.id,
                      self.resolvedForm(
                          for: current,
                          hasHostView: self.hostViewProvider() != nil
                      ) == .sheet
                else { return }
                self.sheetContent = current
            }
        case .card:
            guard let host else {
                if !isTransitioningFromSheet { sheetContent = content }
                return
            }
            if sheetContent != nil {
                // Sheet → card transition (e.g. deleting/shortening a >6-line
                // note): dismiss the sheet first and present the anchored card
                // only after `sheetDidDismiss` fires so the two modals never
                // collide and `sheetDidDismiss` does not dismiss the card.
                isTransitioningFromSheet = true
                pendingPostSheetDismiss = nil
                sheetContent = nil
                return
            }
            if isTransitioningFromSheet {
                // Waiting for the sheet's `onDismiss`; it will re-route.
                return
            }
            cardPresenter.presentCard(
                content,
                theme: theme,
                mode: router.mode,
                noteDraft: router.noteDraft,
                pressedColor: router.pressedColor,
                in: host,
                onAction: { [weak self] action in
                    guard let self else { return }
                    Task { await self.router.route(action) }
                },
                onDraftChange: { [weak self] draft in
                    self?.router.updateDraft(draft)
                },
                onDismiss: { [weak self] in
                    self?.dismissEverything()
                }
            )
        }
    }

    /// Pushes `mode` / `noteDraft` / `pressedColor` into the live anchored card
    /// in place (no dismiss + re-present, keyboard preserved — R2-F6).
    func syncLiveCard() {
        guard let content = router.content,
              sheetContent == nil,
              !isTransitioningFromSheet else { return }
        cardPresenter.updateCard(
            content: content, mode: router.mode, noteDraft: router.noteDraft,
            pressedColor: router.pressedColor
        )
    }

    /// Fired by the popover `.sheet`'s `onDismiss`. Completes a pending
    /// sheet → card transition without clearing router/viewModel state;
    /// otherwise runs any stashed post-dismiss action (share follow-up) and
    /// re-arms state after interactive swipe-down (Bug #302).
    func sheetDidDismiss(theme: ReaderThemeV2) {
        if isTransitioningFromSheet {
            isTransitioningFromSheet = false
            if router.content != nil {
                routePresentation(theme: theme)
                return
            }
        }
        let action = pendingPostSheetDismiss
        pendingPostSheetDismiss = nil
        action?()
        if router.isPresented || viewModel.presented != nil {
            router.dismiss()
            viewModel.dismiss()
        }
        releaseHighlightTapSuppression()
    }

    /// Tears down every popover surface and the view-model + router state.
    func dismissEverything() {
        releaseHighlightTapSuppression()
        isTransitioningFromSheet = false
        sheetContent = nil
        pendingPostSheetDismiss = nil
        cardPresenter.dismissCard()
        router.dismiss()
        viewModel.dismiss()
    }

    private func resolvedForm(
        for content: HighlightPopoverContent,
        hasHostView: Bool
    ) -> HighlightPopoverForm {
        let lineCount = content.note?
            .components(separatedBy: .newlines).count ?? 0
        return HighlightPopoverPresenter.resolvedForm(
            for: content,
            isVoiceOverRunning: isVoiceOverRunning(),
            noteLineCount: lineCount,
            hasHostView: hasHostView
        )
    }

    private func tearDownSurfaces(then completion: @escaping @MainActor () -> Void) {
        if sheetContent != nil || isTransitioningFromSheet {
            isTransitioningFromSheet = false
            pendingPostSheetDismiss = completion
            sheetContent = nil
        } else {
            cardPresenter.dismissCard(completion: completion)
        }
    }

    private func releaseHighlightTapSuppression() {
        if ReaderTapZoneRouter.highlightPopoverVisible {
            ReaderTapZoneRouter.highlightPopoverVisible = false
            ReaderTapZoneRouter.armDismissGrace()
        }
    }
}

// MARK: - The ViewModifier

struct HighlightPopoverModifier: ViewModifier {

    @State private var viewModel: HighlightPopoverViewModel
    @State private var router: HighlightPopoverActionRouter
    @State private var coordinator: HighlightPopoverSurfaceCoordinator
    /// Feature #1121 WI-2: in-flight Edit-handoff auto-open task (cancellable
    /// and token-guarded against rapid taps / newer edit requests).
    @State private var pendingEditTask: Task<Void, Never>?
    @State private var latestEditToken: UUID?

    let theme: ReaderThemeV2
    let chapter: String?

    init(
        viewModel: HighlightPopoverViewModel,
        router: HighlightPopoverActionRouter,
        cardPresenter: any HighlightPopoverPresenting,
        theme: ReaderThemeV2,
        chapter: String?,
        hostViewProvider: @escaping () -> UIView?
    ) {
        _viewModel = State(initialValue: viewModel)
        _router = State(initialValue: router)
        _coordinator = State(
            initialValue: HighlightPopoverSurfaceCoordinator(
                viewModel: viewModel,
                router: router,
                cardPresenter: cardPresenter,
                hostViewProvider: hostViewProvider
            )
        )
        self.theme = theme
        self.chapter = chapter
    }

    func body(content: Content) -> some View {
        content
            .onReceive(
                NotificationCenter.default.publisher(for: .readerHighlightTapped)
            ) { note in
                guard let event = HighlightPopoverRequest.event(from: note) else { return }
                pendingEditTask?.cancel(); pendingEditTask = nil; latestEditToken = nil
                // Task 0079: a tap reaching the page means no popover is truly
                // on screen. If state still says one is, a dismissal was missed;
                // clear it so the same highlight's content changes (nil → value)
                // and `routePresentation` runs again.
                if router.isPresented || viewModel.presented != nil || coordinator.sheetContent != nil {
                    coordinator.dismissEverything()
                }
                Task { await viewModel.handleTap(event, chapter: chapter) }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .readerHighlightEditRequested)
            ) { note in
                guard let request = HighlightPopoverRequest.editRequest(from: note),
                      request.bookFingerprintKey == viewModel.bookFingerprintKey
                else { return }
                pendingEditTask?.cancel()
                latestEditToken = request.token
                pendingEditTask = Task {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard !Task.isCancelled, latestEditToken == request.token else { return }
                    await viewModel.handleTap(
                        ReaderHighlightTapEvent(
                            highlightID: request.highlightID,
                            sourceRect: .zero,
                            openInEditMode: true
                        ),
                        chapter: chapter
                    )
                }
            }
            .onDisappear {
                pendingEditTask?.cancel(); pendingEditTask = nil
                if router.isPresented || coordinator.sheetContent != nil {
                    ReaderTapZoneRouter.highlightPopoverVisible = false
                    ReaderTapZoneRouter.dismissGraceDeadline = .distantPast
                }
            }
            .onChange(of: viewModel.presented) { _, newValue in
                if let newValue {
                    router.present(newValue, initialMode: viewModel.presentedInitialMode)
                } else {
                    router.dismiss()
                }
            }
            .onChange(of: router.content) { _, _ in
                coordinator.routePresentation(theme: theme)
            }
            .onChange(of: router.mode) { _, _ in coordinator.syncLiveCard() }
            .onChange(of: router.pressedColor) { _, _ in coordinator.syncLiveCard() }
            .sheet(
                item: Binding(
                    get: { coordinator.sheetContent },
                    set: { coordinator.sheetContent = $0 }
                ),
                onDismiss: { coordinator.sheetDidDismiss(theme: theme) }
            ) { content in
                HighlightActionCardView(
                    content: content,
                    theme: theme,
                    mode: router.mode,
                    form: .sheet,
                    noteDraft: router.noteDraft,
                    pressedColor: router.pressedColor,
                    onAction: { action in Task { await router.route(action) } },
                    onDraftChange: { router.updateDraft($0) },
                    onDismiss: { coordinator.dismissEverything() }
                )
                .presentationDetents([.fraction(0.5), .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(
                item: Binding(
                    get: { coordinator.shareItem },
                    set: { coordinator.shareItem = $0 }
                )
            ) { item in
                HighlightActivityView(activityItems: [item.text])
            }
    }
}
#endif
