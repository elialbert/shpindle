// Purpose: Bug #249 / Task 0014 — `HighlightsSheet`'s delete, copy, and edit
// handlers for the per-row affordances (⋯ menu, swipe drawer, long-press
// context menu, and inline confirm strip). Delete delegates target & confirm
// decisions to `HighlightsSheetDeletePolicy`: plain highlights remove
// immediately, annotated highlights / notes confirm, and the Notes filter
// deletes only the note on a highlight while keeping the highlight.
//
// @coordinates-with: HighlightsSheet.swift, HighlightsSheetDeletePolicy.swift,
//   NotesRowState.swift, NotesActionMenu.swift, HighlightListViewModel.swift,
//   AnnotationListViewModel.swift

#if canImport(UIKit)
import SwiftUI
import UIKit

extension HighlightsSheet {

    // MARK: - Per-row handlers (the design's `handlers(id)` closures)

    /// Open the ⋯ action menu over `rowId`.
    func openMenu(for rowId: UUID) {
        rowState = rowState.openingMenu(for: rowId)
    }

    /// Handles a Delete tap from the ⋯ menu, swipe drawer, or context menu.
    /// Confirms only when user-authored note text would be lost; otherwise
    /// deletes immediately (Task 0014).
    func requestDelete(_ item: AnnotationStreamItem) {
        if HighlightsSheetDeletePolicy.requiresConfirmation(for: item, filter: activeFilter) {
            beginDeleteConfirmation(for: item.id)
        } else {
            Task { await confirmDelete(item) }
        }
    }

    /// Begin delete confirmation on `rowId` (shows the inline confirm strip).
    func beginDeleteConfirmation(for rowId: UUID) {
        rowState = rowState.confirmingDelete(for: rowId)
    }

    /// Reveal the left-swipe drawer on `rowId`.
    func revealSwipe(for rowId: UUID) {
        rowState = rowState.revealingSwipe(for: rowId)
    }

    /// Cancel / Undo / scrim tap — return every row to rest. No delete.
    func dismissRowState() {
        rowState = rowState.dismissed()
    }

    /// Confirm the delete for `item`: flip to the spinner phase, run the
    /// `PersistenceActor`-backed remove through the loaded VM, then either
    /// dismiss (success — the stream reflows the row out) or show the error
    /// chip (failure).
    func confirmDelete(_ item: AnnotationStreamItem) async {
        let id = item.id
        rowState = rowState.deleting(id)
        let ok = await performDelete(item)
        // Async-race guard: if the user moved on to another row (or dismissed)
        // while this delete was in flight, `rowState` is no longer THIS row in
        // `.deleting`. The persistence remove still committed (the record is
        // gone from the stream regardless), but we must NOT clobber whatever
        // interaction the user has since started on another row.
        guard rowState.activeRowId == id, rowState.phase == .deleting else { return }
        if ok {
            // The VM already removed the record from its in-memory array, so
            // `currentStream` no longer contains the row. Returning to rest
            // lets the LazyVStack drop it.
            rowState = rowState.dismissed()
        } else {
            rowState = rowState.failed(id)
        }
    }

    /// Retry a failed delete — re-invoke the same remove.
    func retryDelete(_ item: AnnotationStreamItem) async {
        await confirmDelete(item)
    }

    /// Copy the row's text to the pasteboard. In the Notes filter a highlight
    /// copies its note body; otherwise a highlight copies its quoted passage
    /// and a standalone note copies its body.
    func copy(_ item: AnnotationStreamItem) {
        switch item {
        case .highlight(let record):
            if activeFilter == .notes, let note = record.note, !note.isEmpty {
                UIPasteboard.general.string = note
            } else {
                UIPasteboard.general.string = record.selectedText
            }
        case .standalone(let record):
            UIPasteboard.general.string = record.content
        }
        rowState = rowState.dismissed()
    }

    /// Edit handoff — navigate to the passage and dismiss the sheet so the
    /// user lands where the in-reader edit affordance (the highlight popover
    /// for highlights, the note editor for standalones) is reachable. The
    /// sheet itself does not embed an editor (the design's "handoff, not
    /// re-implementation"). Auto-opening the editor after the jump is tracked
    /// as a follow-up (the in-reader popover only opens on a real
    /// `.readerHighlightTapped`, which has no programmatic post-navigation
    /// entry point yet).
    func edit(_ item: AnnotationStreamItem) {
        rowState = rowState.dismissed()
        // Navigate to the passage (the #1080 handoff) …
        switch item {
        case .highlight(let record):  onNavigate(record.locator)
        case .standalone(let record): onNavigate(record.locator)
        }
        onDismiss()
        // … then Feature #1121 WI-2: request the in-reader editor to auto-open.
        // For a highlight we post `.readerHighlightEditRequested`; the mounted
        // `HighlightPopoverModifier` resolves the record (book-scoped) and opens
        // the unified card in editing mode. A standalone-note editor path is WI-3
        // (still navigate-only). The book key + a single-flight token scope/order
        // the request (HighlightEditHandoff + the VM's latest-token supersession).
        switch HighlightEditHandoff.action(
            for: item, bookFingerprintKey: bookFingerprintKey, token: UUID()
        ) {
        case .requestHighlightEdit(let request):
            NotificationCenter.default.post(
                name: .readerHighlightEditRequested, object: request
            )
        case .openStandaloneNote:
            break // WI-3
        }
    }

    // MARK: - Delete plumbing

    /// Runs the policy-resolved delete through the loaded view model.
    private func performDelete(_ item: AnnotationStreamItem) async -> Bool {
        switch HighlightsSheetDeletePolicy.target(for: item, filter: activeFilter) {
        case .removeHighlight:
            guard case .highlight(let record) = item, let vm = highlightVM else { return false }
            await vm.removeHighlight(highlightId: record.highlightId)
            return vm.errorMessage == nil
        case .clearHighlightNote:
            guard case .highlight(let record) = item, let vm = highlightVM else { return false }
            await vm.updateNote(highlightId: record.highlightId, note: nil)
            return vm.errorMessage == nil
        case .removeStandaloneAnnotation:
            guard case .standalone(let record) = item, let vm = annotationVM else { return false }
            await vm.removeAnnotation(annotationId: record.annotationId)
            return vm.errorMessage == nil
        }
    }

    /// Maps a stream item + active filter to its action kind for menu/confirm copy.
    func actionKind(for item: AnnotationStreamItem) -> NotesActionKind {
        switch item {
        case .highlight:
            return activeFilter == .notes ? .highlightNote : .highlight
        case .standalone:
            return .standalone
        }
    }

    // MARK: - Card composition (the design's `HighlightCardV4` shell)

    /// The card itself, with the trailing ⋯ accessory and the
    /// phase-appropriate body override (confirm strip / error chip / spinner
    /// mute) wired in.
    @ViewBuilder
    func cardContent(for item: AnnotationStreamItem, phase: NotesRowPhase) -> some View {
        let overrides = phaseUsesBodyOverride(phase)
        // Tap-to-jump is suppressed while any non-default interaction (menu /
        // confirm / swipe / deleting / error) owns the row — so an outside tap
        // dismisses the interaction rather than navigating (the design
        // disables jump in `menu-open`; same logic for the other phases).
        let canJump = (phase == .default)
        switch item {
        case .highlight(let record):
            HighlightCardV3(
                theme: theme,
                highlight: record,
                metaLabel: MergedAnnotationList.withReplyLabel(
                    metaLabel(for: record.locator), replyTo: record.replyTo,
                    own: highlights, teammates: teammateFeed.displays),
                onJump: { onNavigate($0); onDismiss() },
                usesBodyOverride: overrides,
                jumpEnabled: canJump,
                metaTrailing: { moreAccessory(for: item, phase: phase) },
                bodyOverride: { deleteBodyOverride(for: item, phase: phase) }
            )
            .accessibilityIdentifier("highlightCard-\(record.highlightId)")
        case .standalone(let record):
            StandaloneNoteCard(
                theme: theme,
                note: record,
                metaLabel: metaLabel(for: record.locator),
                onJump: { onNavigate($0); onDismiss() },
                usesBodyOverride: overrides,
                jumpEnabled: canJump,
                metaTrailing: { moreAccessory(for: item, phase: phase) },
                bodyOverride: { deleteBodyOverride(for: item, phase: phase) }
            )
            .accessibilityIdentifier("standaloneNoteCard-\(record.annotationId)")
        }
    }

    /// The confirm strip / error chip replaces the body for these phases.
    func phaseUsesBodyOverride(_ phase: NotesRowPhase) -> Bool {
        switch phase {
        case .confirming, .deleting, .error: return true
        default: return false
        }
    }

    /// The trailing meta-row accessory: the ⋯ button at rest / menu-open; a
    /// spinner + "Deleting…" while the delete is in flight (the design hides
    /// the ⋯ during `deleting`); nothing during swipe / confirm / error (the
    /// drawer or the body strip owns the row then).
    @ViewBuilder
    func moreAccessory(for item: AnnotationStreamItem, phase: NotesRowPhase) -> some View {
        switch phase {
        case .deleting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Deleting…")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(theme.subColor))
            }
        case .swipeRevealed, .confirming, .error:
            EmptyView()
        default:
            NotesMoreButton(
                theme: theme,
                isActive: phase == .menuOpen,
                accessibilityLabel: moreButtonLabel(for: item),
                onTap: { openMenu(for: item.id) }
            )
        }
    }

    /// The body region replacement for the confirm / error phases. Returns an
    /// `EmptyView` for every other phase (the card then renders its normal
    /// body — gated by `usesBodyOverride`).
    @ViewBuilder
    func deleteBodyOverride(for item: AnnotationStreamItem, phase: NotesRowPhase) -> some View {
        switch phase {
        case .confirming, .deleting:
            NotesDeleteConfirm(
                theme: theme,
                kind: actionKind(for: item),
                isBusy: phase == .deleting,
                onCancel: { dismissRowState() },
                onConfirm: { Task { await confirmDelete(item) } }
            )
        case .error:
            let kind = actionKind(for: item)
            NotesRowError(
                theme: theme,
                message: kind == .highlight
                    ? "Couldn't remove highlight. Tap retry."
                    : "Couldn't delete the note. Tap retry.",
                onRetry: { Task { await retryDelete(item) } },
                onUndo: { dismissRowState() }
            )
        default:
            EmptyView()
        }
    }

    /// VoiceOver label for the ⋯ button — names the row's kind + chapter.
    func moreButtonLabel(for item: AnnotationStreamItem) -> String {
        switch item {
        case .highlight(let r):
            let chapter = chapterTitle(for: r.locator) ?? "this position"
            return "Actions for highlight on \(chapter)"
        case .standalone(let r):
            let chapter = chapterTitle(for: r.locator) ?? "this position"
            return "Actions for note on \(chapter)"
        }
    }
}
#endif
