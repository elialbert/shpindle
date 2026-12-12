// Purpose: Feature #64 WI-4 — tests for `HighlightPopoverActionRouter`, the
// `@MainActor @Observable` state + dispatch core of the unified
// highlight-action popover. The SwiftUI `HighlightPopoverModifier` is a thin
// observer of this router; the router holds the popover's `mode` / `noteDraft`
// / `pressedColor` / `shareItem` state and routes every `HighlightPopoverAction`.
//
// Covers the plan §6 `HighlightPopoverModifier` matrix at the testable core:
// changeColor → the mutating boundary's changeColor (or the Foliate bridge);
// saveNote → updateNote; copy → pasteboard; share → shareItem set + popover
// dismissed; requestDelete → mode becomes confirmingDelete; confirmDelete →
// delete; .notFound outcome → dismiss; .failed → stays open, no local
// mutation; cancelEdit → mode back to reading; beginEdit → editing + draft
// seeded from the note; the presenter-owned noteDraft resets on a highlight
// swap.

#if canImport(UIKit)
import Testing
import Foundation
import CoreGraphics
import UIKit
@testable import Shpindle

// MARK: - Helpers

private let routerFP = DocumentFingerprint(
    contentSHA256: "router_test_sha_0000000000000000000000000000000000000000",
    fileByteCount: 100, format: .epub
)

@MainActor
private func routerContent(
    id: UUID = UUID(), note: String? = nil, color: String = "yellow"
) -> HighlightPopoverContent {
    HighlightPopoverContent(
        id: id, note: note, highlightedText: "the passage", colorName: color,
        createdAt: Date(timeIntervalSince1970: 1), chapter: "Ch. 1",
        sourceRect: CGRect(x: 1, y: 2, width: 30, height: 14), anchor: nil
    )
}

@MainActor
private func routerRecord(
    id: UUID, note: String? = nil, color: String = "pink"
) -> HighlightRecord {
    let locator = Locator.validated(bookFingerprint: routerFP, cfi: "x")!
    return HighlightRecord(
        highlightId: id, locator: locator, anchor: nil, profileKey: "k",
        selectedText: "the passage", color: color, note: note,
        createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2)
    )
}

/// A `HighlightMutating` mock recording every call + returning a scripted
/// outcome, with optional deterministic continuation suspension for race tests.
@MainActor
private final class MutatingMock: HighlightMutating {
    var changeColorCalls: [(id: UUID, color: String)] = []
    var updateNoteCalls: [(id: UUID, note: String?)] = []
    var deleteCalls: [UUID] = []
    var colorOutcome: HighlightMutationOutcome = .failed
    var noteOutcome: HighlightMutationOutcome = .failed
    var deleteOutcome: HighlightMutationOutcome = .failed

    var suspendNextCall = false
    private var enteredSuspendedCall = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var pendingOutcomeContinuation: CheckedContinuation<HighlightMutationOutcome, Never>?

    func waitUntilSuspended() async {
        if enteredSuspendedCall {
            enteredSuspendedCall = false
            return
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            enteredWaiter = cont
        }
    }

    func resumeSuspended(with outcome: HighlightMutationOutcome) {
        let cont = pendingOutcomeContinuation
        pendingOutcomeContinuation = nil
        cont?.resume(returning: outcome)
    }

    private func awaitIfSuspended(
        fallback: HighlightMutationOutcome
    ) async -> HighlightMutationOutcome {
        guard suspendNextCall else { return fallback }
        suspendNextCall = false
        return await withCheckedContinuation { cont in
            pendingOutcomeContinuation = cont
            if let waiter = enteredWaiter {
                enteredWaiter = nil
                waiter.resume()
            } else {
                enteredSuspendedCall = true
            }
        }
    }

    func changeColor(highlightID: UUID, to color: String) async -> HighlightMutationOutcome {
        changeColorCalls.append((highlightID, color))
        return await awaitIfSuspended(fallback: colorOutcome)
    }

    func updateNote(highlightID: UUID, note: String?) async -> HighlightMutationOutcome {
        updateNoteCalls.append((highlightID, note))
        return await awaitIfSuspended(fallback: noteOutcome)
    }

    func deleteHighlight(highlightID: UUID) async -> HighlightMutationOutcome {
        deleteCalls.append(highlightID)
        return await awaitIfSuspended(fallback: deleteOutcome)
    }
}

private struct StaticLookupMock: HighlightLookup {
    let records: [UUID: HighlightRecord]

    func highlight(withID id: UUID, forBookWithKey key: String) async throws -> HighlightRecord? {
        records[id]
    }
}

@MainActor
private final class CardPresenterSpy: HighlightPopoverPresenting {
    private(set) var presentedContent: HighlightPopoverContent?
    private(set) var presentedMode: HighlightPopoverMode?
    private(set) var presentCalls: [HighlightPopoverContent] = []
    private(set) var dismissCount = 0

    func presentCard(
        _ content: HighlightPopoverContent,
        theme: ReaderThemeV2,
        mode: HighlightPopoverMode,
        noteDraft: String,
        pressedColor: NamedHighlightColor?,
        in view: UIView,
        onAction: @escaping (HighlightPopoverAction) -> Void,
        onDraftChange: @escaping (String) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        presentCalls.append(content)
        presentedContent = content
        presentedMode = mode
    }

    func updateCard(
        content: HighlightPopoverContent,
        mode: HighlightPopoverMode,
        noteDraft: String,
        pressedColor: NamedHighlightColor?
    ) {
        guard presentedContent != nil else { return }
        presentedContent = content
        presentedMode = mode
    }

    func dismissCard(completion: (@MainActor () -> Void)?) {
        dismissCount += 1
        presentedContent = nil
        presentedMode = nil
        completion?()
    }
}

// MARK: - Tests

@Suite("HighlightPopoverActionRouter")
@MainActor
struct HighlightPopoverActionRouterTests {

    private func makeRouter(
        mutating: MutatingMock = MutatingMock()
    ) -> HighlightPopoverActionRouter {
        // The router is format-agnostic — it dispatches every action through
        // one `HighlightMutating` boundary. Non-Foliate formats inject a
        // `HighlightCoordinator`; the Foliate format injects its own
        // `HighlightMutating` conformer (WI-9). The router never branches on
        // format itself.
        HighlightPopoverActionRouter(mutating: mutating)
    }

    // MARK: Mode transitions & conditional confirm (Task 0014)

    @Test func requestDelete_withNote_entersConfirmingDeleteWithoutDeleting() async {
        let mutating = MutatingMock()
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(note: "keep this thought"))
        await router.route(.requestDelete)
        #expect(router.mode == .confirmingDelete)
        #expect(mutating.deleteCalls.isEmpty)
        #expect(router.isPresented)
    }

    @Test func requestDelete_withoutNote_deletesImmediatelyWithoutConfirm() async {
        let mutating = MutatingMock()
        let id = UUID()
        mutating.deleteOutcome = .success(routerRecord(id: id))
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(id: id, note: nil))
        await router.route(.requestDelete)
        #expect(mutating.deleteCalls == [id])
        #expect(!router.isPresented)
    }

    @Test func requestDelete_whitespaceOnlyNote_deletesImmediatelyWithoutConfirm() async {
        let mutating = MutatingMock()
        let id = UUID()
        mutating.deleteOutcome = .success(routerRecord(id: id))
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(id: id, note: "   \n\t  "))
        await router.route(.requestDelete)
        #expect(mutating.deleteCalls == [id])
        #expect(!router.isPresented)
    }

    @Test func requestDelete_withoutNote_failed_staysOpenInReading() async {
        let mutating = MutatingMock()
        mutating.deleteOutcome = .failed
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(note: nil))
        await router.route(.requestDelete)
        #expect(mutating.deleteCalls.count == 1)
        #expect(router.isPresented)
        #expect(router.mode == .reading)
    }

    @Test func requestDelete_withoutNote_notFound_dismisses() async {
        let mutating = MutatingMock()
        mutating.deleteOutcome = .notFound
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(note: nil))
        await router.route(.requestDelete)
        #expect(!router.isPresented)
    }

    @Test func cancelEdit_returnsToReading() async {
        let router = makeRouter()
        router.present(routerContent(note: "a note"))
        await router.route(.beginEdit)
        #expect(router.mode == .editing)
        await router.route(.cancelEdit)
        #expect(router.mode == .reading)
    }

    @Test func beginEdit_entersEditingAndSeedsDraftFromNote() async {
        let router = makeRouter()
        router.present(routerContent(note: "existing note"))
        await router.route(.beginEdit)
        #expect(router.mode == .editing)
        #expect(router.noteDraft == "existing note")
    }

    @Test func beginEdit_emptyNote_seedsEmptyDraft() async {
        let router = makeRouter()
        router.present(routerContent(note: nil))
        await router.route(.beginEdit)
        #expect(router.noteDraft == "")
    }

    // MARK: Feature #1121 — present(initialMode:)

    @Test func present_defaultInitialModeIsReading() {
        let router = makeRouter()
        router.present(routerContent(note: "a note"))
        #expect(router.mode == .reading)
        #expect(router.noteDraft == "") // reading never seeds a draft
    }

    @Test func present_editingInitialMode_opensEditingAndSeedsDraftFromNote() {
        let router = makeRouter()
        router.present(routerContent(note: "existing note"), initialMode: .editing)
        #expect(router.mode == .editing)
        #expect(router.noteDraft == "existing note") // seeded so the editor is ready
    }

    @Test func present_editingInitialMode_emptyNote_seedsEmptyDraft() {
        let router = makeRouter()
        router.present(routerContent(note: nil), initialMode: .editing)
        #expect(router.mode == .editing)
        #expect(router.noteDraft == "")
    }

    // MARK: changeColor

    @Test func changeColor_success_callsMutatingAndRefreshesContent() async {
        let mutating = MutatingMock()
        let id = UUID()
        mutating.colorOutcome = .success(routerRecord(id: id, color: "green"))
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(id: id, color: "yellow"))

        await router.route(.changeColor(.green))

        #expect(mutating.changeColorCalls.count == 1)
        #expect(mutating.changeColorCalls.first?.color == "green")
        // A success refreshes the on-screen content with the new color.
        #expect(router.content?.colorName == "green")
        #expect(router.isPresented)
    }

    @Test func changeColor_notFound_dismisses() async {
        let mutating = MutatingMock()
        mutating.colorOutcome = .notFound
        let router = makeRouter(mutating: mutating)
        router.present(routerContent())
        await router.route(.changeColor(.blue))
        #expect(!router.isPresented)
    }

    @Test func changeColor_failed_staysOpenContentUnchanged() async {
        let mutating = MutatingMock()
        mutating.colorOutcome = .failed
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(color: "yellow"))
        await router.route(.changeColor(.pink))
        #expect(router.isPresented)
        // A failure makes no local mutation.
        #expect(router.content?.colorName == "yellow")
    }

    // MARK: saveNote

    @Test func saveNote_success_callsUpdateNoteRefreshesAndReturnsToReading() async {
        let mutating = MutatingMock()
        let id = UUID()
        mutating.noteOutcome = .success(routerRecord(id: id, note: "saved note"))
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(id: id, note: nil))
        await router.route(.beginEdit)

        await router.route(.saveNote("saved note"))

        #expect(mutating.updateNoteCalls.count == 1)
        #expect(mutating.updateNoteCalls.first?.note == "saved note")
        #expect(router.content?.note == "saved note")
        // A successful save returns the card to the reading mode.
        #expect(router.mode == .reading)
    }

    @Test func saveNote_failed_staysInEditing() async {
        let mutating = MutatingMock()
        mutating.noteOutcome = .failed
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(note: "old"))
        await router.route(.beginEdit)
        await router.route(.saveNote("new draft"))
        // A failed save keeps the editor open so the user can retry.
        #expect(router.mode == .editing)
        #expect(router.isPresented)
    }

    @Test func saveNote_notFound_dismisses() async {
        let mutating = MutatingMock()
        mutating.noteOutcome = .notFound
        let router = makeRouter(mutating: mutating)
        router.present(routerContent())
        await router.route(.beginEdit)
        await router.route(.saveNote("x"))
        #expect(!router.isPresented)
    }

    // MARK: confirmDelete (annotated highlight)

    @Test func confirmDelete_success_deletesAndDismisses() async {
        let mutating = MutatingMock()
        let id = UUID()
        mutating.deleteOutcome = .success(routerRecord(id: id, note: "a note"))
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(id: id, note: "a note"))
        await router.route(.requestDelete)
        #expect(router.mode == .confirmingDelete)
        await router.route(.confirmDelete)
        #expect(mutating.deleteCalls == [id])
        #expect(!router.isPresented)
    }

    /// A concurrent-deletion race (`.notFound`) on confirmDelete also
    /// dismisses — the highlight no longer exists.
    @Test func confirmDelete_notFound_dismisses() async {
        let mutating = MutatingMock()
        mutating.deleteOutcome = .notFound
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(note: "a note"))
        await router.route(.requestDelete)
        await router.route(.confirmDelete)
        #expect(!router.isPresented)
    }

    /// A genuine persistence failure on confirmDelete keeps the popover and
    /// returns the card to the reading mode out of the confirm sub-state.
    @Test func confirmDelete_failed_staysOpenReturnsToReading() async {
        let mutating = MutatingMock()
        mutating.deleteOutcome = .failed
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(note: "a note"))
        await router.route(.requestDelete)
        #expect(router.mode == .confirmingDelete)
        await router.route(.confirmDelete)
        #expect(router.isPresented)
        #expect(router.mode == .reading)
    }

    // MARK: deleteNote (Task 0014 — keeps highlight)

    @Test func requestDeleteNote_withNote_entersConfirmingDeleteNote() async {
        let mutating = MutatingMock()
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(note: "my note"))
        await router.route(.requestDeleteNote)
        #expect(router.mode == .confirmingDeleteNote)
        #expect(mutating.updateNoteCalls.isEmpty)
        #expect(mutating.deleteCalls.isEmpty)
    }

    @Test func requestDeleteNote_withoutNote_isNoOp() async {
        let mutating = MutatingMock()
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(note: nil))
        await router.route(.requestDeleteNote)
        #expect(router.mode == .reading)
        #expect(mutating.updateNoteCalls.isEmpty)
    }

    @Test func confirmDeleteNote_success_clearsNoteAndKeepsHighlight() async {
        let mutating = MutatingMock()
        let id = UUID()
        mutating.noteOutcome = .success(routerRecord(id: id, note: nil, color: "yellow"))
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(id: id, note: "note to drop", color: "yellow"))
        await router.route(.requestDeleteNote)
        await router.route(.confirmDeleteNote)

        #expect(mutating.updateNoteCalls.count == 1)
        #expect(mutating.updateNoteCalls.first?.id == id)
        #expect(mutating.updateNoteCalls.first?.note == nil)
        #expect(mutating.deleteCalls.isEmpty)
        #expect(router.isPresented)
        #expect(router.content?.id == id)
        #expect(router.content?.note == nil)
        #expect(router.content?.isEmpty == true)
        #expect(router.mode == .reading)
    }

    @Test func confirmDeleteNote_failed_staysOpenInReadingWithNoteIntact() async {
        let mutating = MutatingMock()
        mutating.noteOutcome = .failed
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(note: "keep me"))
        await router.route(.requestDeleteNote)
        await router.route(.confirmDeleteNote)
        #expect(router.isPresented)
        #expect(router.mode == .reading)
        #expect(router.content?.note == "keep me")
    }

    @Test func confirmDeleteNote_notFound_dismisses() async {
        let mutating = MutatingMock()
        mutating.noteOutcome = .notFound
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(note: "gone"))
        await router.route(.requestDeleteNote)
        await router.route(.confirmDeleteNote)
        #expect(!router.isPresented)
    }

    @Test func cancelEdit_fromConfirmingDeleteNote_returnsToReading() async {
        let mutating = MutatingMock()
        let router = makeRouter(mutating: mutating)
        router.present(routerContent(note: "my note"))
        await router.route(.requestDeleteNote)
        #expect(router.mode == .confirmingDeleteNote)
        await router.route(.cancelEdit)
        #expect(router.mode == .reading)
        #expect(mutating.updateNoteCalls.isEmpty)
    }

    // MARK: copy & share

    @Test func copy_putsExcerptOnPasteboardAndDismisses() async {
        let router = makeRouter()
        router.present(routerContent())
        await router.route(.copy)
        #expect(UIPasteboard.general.string == "the passage")
        #expect(!router.isPresented)
    }

    @Test func share_setsPendingShareTextWithExcerptAndDismisses() async {
        let router = makeRouter()
        router.present(routerContent())
        await router.route(.share)
        // The router records the share text; the modifier consumes it AFTER
        // the popover surface has dismissed (so two modals never stack).
        #expect(router.pendingShareText == "the passage")
        #expect(!router.isPresented)
    }

    @Test func clearPendingShare_clearsTheText() async {
        let router = makeRouter()
        router.present(routerContent())
        await router.route(.share)
        #expect(router.pendingShareText != nil)
        router.clearPendingShare()
        #expect(router.pendingShareText == nil)
    }

    // MARK: presenter-owned draft reset on a highlight swap

    @Test func present_differentHighlight_resetsDraftAndMode() async {
        let router = makeRouter()
        router.present(routerContent(id: UUID(), note: "first note"))
        await router.route(.beginEdit)
        router.updateDraft("a half-typed edit")
        #expect(router.noteDraft == "a half-typed edit")

        // A rapid second tap on a DIFFERENT highlight must not carry the
        // stale draft or the editing mode.
        router.present(routerContent(id: UUID(), note: "second note"))
        #expect(router.mode == .reading)
        #expect(router.noteDraft == "")
    }

    @Test func dismiss_clearsPresentedAndResetsState() async {
        let router = makeRouter()
        router.present(routerContent(note: "n"))
        await router.route(.beginEdit)
        router.dismiss()
        #expect(!router.isPresented)
        #expect(router.content == nil)
        #expect(router.mode == .reading)
    }

    // MARK: Stale async completion guards (PR #12 Finding 2)

    @Test func confirmDeleteNote_staleSuccessAfterSwitchingToB_leavesBUntouched() async {
        let mutating = MutatingMock()
        mutating.suspendNextCall = true
        let router = makeRouter(mutating: mutating)

        let idA = UUID()
        let idB = UUID()
        router.present(routerContent(id: idA, note: "A note", color: "yellow"))
        await router.route(.requestDeleteNote)

        let deleteTask = Task { await router.route(.confirmDeleteNote) }
        await mutating.waitUntilSuspended()

        // Switch presentation to B (and enter editing with a draft) before A completes.
        router.present(routerContent(id: idB, note: "B note", color: "blue"), initialMode: .editing)
        router.updateDraft("B draft")

        mutating.resumeSuspended(with: .success(routerRecord(id: idA, note: nil, color: "yellow")))
        await deleteTask.value

        #expect(router.isPresented)
        #expect(router.content?.id == idB)
        #expect(router.content?.note == "B note")
        #expect(router.content?.colorName == "blue")
        #expect(router.mode == .editing)
        #expect(router.noteDraft == "B draft")
    }

    @Test func confirmDeleteNote_staleNotFoundAfterSwitchingToB_leavesBUntouched() async {
        let mutating = MutatingMock()
        mutating.suspendNextCall = true
        let router = makeRouter(mutating: mutating)

        let idA = UUID()
        let idB = UUID()
        router.present(routerContent(id: idA, note: "A note", color: "yellow"))
        await router.route(.requestDeleteNote)

        let deleteTask = Task { await router.route(.confirmDeleteNote) }
        await mutating.waitUntilSuspended()

        router.present(routerContent(id: idB, note: "B note", color: "green"))

        mutating.resumeSuspended(with: .notFound)
        await deleteTask.value

        #expect(router.isPresented)
        #expect(router.content?.id == idB)
        #expect(router.content?.note == "B note")
        #expect(router.content?.colorName == "green")
        #expect(router.mode == .reading)
    }

    @Test func saveNote_staleCompletionsAfterSwitchingToB_leaveBUntouched() async {
        for outcome in [
            HighlightMutationOutcome.success(routerRecord(id: UUID(), note: "A saved")),
            HighlightMutationOutcome.notFound
        ] {
            let mutating = MutatingMock()
            mutating.suspendNextCall = true
            let router = makeRouter(mutating: mutating)

            let idA = UUID()
            let idB = UUID()
            let resolvedOutcome: HighlightMutationOutcome = switch outcome {
            case .success: .success(routerRecord(id: idA, note: "A saved"))
            case .notFound: .notFound
            case .failed: .failed
            }
            router.present(routerContent(id: idA, note: "A old"))
            await router.route(.beginEdit)

            let saveTask = Task { await router.route(.saveNote("A saved")) }
            await mutating.waitUntilSuspended()

            router.present(routerContent(id: idB, note: "B note", color: "pink"), initialMode: .editing)
            router.updateDraft("B draft")

            mutating.resumeSuspended(with: resolvedOutcome)
            await saveTask.value

            #expect(router.isPresented)
            #expect(router.content?.id == idB)
            #expect(router.content?.note == "B note")
            #expect(router.mode == .editing)
            #expect(router.noteDraft == "B draft")
        }
    }

    @Test func changeColor_staleCompletionsAfterSwitchingToB_leaveBUntouched() async {
        for isNotFound in [false, true] {
            let mutating = MutatingMock()
            mutating.suspendNextCall = true
            let router = makeRouter(mutating: mutating)

            let idA = UUID()
            let idB = UUID()
            router.present(routerContent(id: idA, color: "yellow"))

            let colorTask = Task { await router.route(.changeColor(.green)) }
            await mutating.waitUntilSuspended()

            router.present(routerContent(id: idB, note: "B note", color: "blue"))

            let outcome: HighlightMutationOutcome = isNotFound
                ? .notFound
                : .success(routerRecord(id: idA, color: "green"))
            mutating.resumeSuspended(with: outcome)
            await colorTask.value

            #expect(router.isPresented)
            #expect(router.content?.id == idB)
            #expect(router.content?.colorName == "blue")
        }
    }

    @Test func confirmDelete_staleCompletionsAfterSwitchingToB_leaveBUntouched() async {
        for isNotFound in [false, true] {
            let mutating = MutatingMock()
            mutating.suspendNextCall = true
            let router = makeRouter(mutating: mutating)

            let idA = UUID()
            let idB = UUID()
            router.present(routerContent(id: idA, note: "A note"))
            await router.route(.requestDelete)

            let deleteTask = Task { await router.route(.confirmDelete) }
            await mutating.waitUntilSuspended()

            router.present(routerContent(id: idB, note: "B note", color: "pink"))

            let outcome: HighlightMutationOutcome = isNotFound
                ? .notFound
                : .success(routerRecord(id: idA, note: "A note"))
            mutating.resumeSuspended(with: outcome)
            await deleteTask.value

            #expect(router.isPresented)
            #expect(router.content?.id == idB)
            #expect(router.content?.note == "B note")
        }
    }

    // MARK: Sheet → card transition on deleting a long (>6-line) note (PR #12 Finding 1)

    @Test func deleteLongNote_transitionsSheetToCardAndKeepsCardPresentedForSameHighlight() async throws {
        defer {
            ReaderTapZoneRouter.highlightPopoverVisible = false
            ReaderTapZoneRouter.dismissGraceDeadline = .distantPast
        }

        let id = UUID()
        let longNote = (1...8).map { "Line \($0)" }.joined(separator: "\n")
        let initialRecord = routerRecord(id: id, note: longNote, color: "yellow")
        let clearedRecord = routerRecord(id: id, note: nil, color: "yellow")

        let viewModel = HighlightPopoverViewModel(
            persistence: StaticLookupMock(records: [id: initialRecord]),
            bookFingerprintKey: routerFP.canonicalKey
        )
        let mutating = MutatingMock()
        mutating.noteOutcome = .success(clearedRecord)
        let router = makeRouter(mutating: mutating)
        let spy = CardPresenterSpy()
        let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let coordinator = HighlightPopoverSurfaceCoordinator(
            viewModel: viewModel,
            router: router,
            cardPresenter: spy,
            hostViewProvider: { hostView },
            isVoiceOverRunning: { false }
        )

        // Tap the highlight with a >6-line note → opens as a sheet.
        await viewModel.handleTap(
            ReaderHighlightTapEvent(
                highlightID: id,
                sourceRect: CGRect(x: 20, y: 120, width: 140, height: 22)
            ),
            chapter: "Ch. 1"
        )
        let presented = try #require(viewModel.presented)
        router.present(presented)
        coordinator.routePresentation(theme: .paper)

        #expect(coordinator.sheetContent?.id == id)
        #expect(spy.presentedContent == nil)

        // Delete the long note → refreshed content has 0 lines (card form).
        await router.route(.requestDeleteNote)
        await router.route(.confirmDeleteNote)
        coordinator.routePresentation(theme: .paper)

        // Sheet is dismissing first; card waits for `sheetDidDismiss` to avoid modal collision.
        #expect(coordinator.sheetContent == nil)
        #expect(spy.presentedContent == nil)
        #expect(router.isPresented)

        // SwiftUI fires `.sheet(onDismiss:)` when the sheet finishes dismissing.
        coordinator.sheetDidDismiss(theme: .paper)

        // Card is now presented for the SAME highlight, with note cleared, and router/VM stay live.
        #expect(coordinator.sheetContent == nil)
        #expect(spy.presentedContent?.id == id)
        #expect(spy.presentedContent?.note == nil)
        #expect(spy.presentedMode == .reading)
        #expect(spy.presentCalls.count == 1)
        #expect(router.isPresented)
        #expect(router.content?.id == id)
        #expect(viewModel.presented?.id == id)
        #expect(ReaderTapZoneRouter.highlightPopoverVisible)
    }

    @Test func sheetInteractiveSwipeDown_stillDismissesRouterAndViewModel() async throws {
        defer {
            ReaderTapZoneRouter.highlightPopoverVisible = false
            ReaderTapZoneRouter.dismissGraceDeadline = .distantPast
        }

        let id = UUID()
        let longNote = (1...8).map { "Line \($0)" }.joined(separator: "\n")
        let record = routerRecord(id: id, note: longNote, color: "yellow")
        let viewModel = HighlightPopoverViewModel(
            persistence: StaticLookupMock(records: [id: record]),
            bookFingerprintKey: routerFP.canonicalKey
        )
        let router = makeRouter()
        let spy = CardPresenterSpy()
        let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let coordinator = HighlightPopoverSurfaceCoordinator(
            viewModel: viewModel,
            router: router,
            cardPresenter: spy,
            hostViewProvider: { hostView },
            isVoiceOverRunning: { false }
        )

        await viewModel.handleTap(
            ReaderHighlightTapEvent(
                highlightID: id,
                sourceRect: CGRect(x: 20, y: 120, width: 140, height: 22)
            ),
            chapter: "Ch. 1"
        )
        router.present(try #require(viewModel.presented))
        coordinator.routePresentation(theme: .paper)
        #expect(coordinator.sheetContent?.id == id)

        // Simulate interactive swipe-down: SwiftUI clears binding and invokes `sheetDidDismiss`.
        coordinator.sheetContent = nil
        coordinator.sheetDidDismiss(theme: .paper)

        #expect(!router.isPresented)
        #expect(viewModel.presented == nil)
        #expect(spy.presentedContent == nil)
        #expect(!ReaderTapZoneRouter.highlightPopoverVisible)
    }

    @Test func routerInitiatedDismiss_clearsViewModel_soSameHighlightReopens() async throws {
        defer {
            ReaderTapZoneRouter.highlightPopoverVisible = false
            ReaderTapZoneRouter.dismissGraceDeadline = .distantPast
        }
        let id = UUID()
        let record = routerRecord(id: id, note: "short", color: "yellow")
        let viewModel = HighlightPopoverViewModel(
            persistence: StaticLookupMock(records: [id: record]),
            bookFingerprintKey: routerFP.canonicalKey
        )
        let router = makeRouter()
        let spy = CardPresenterSpy()
        let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let coordinator = HighlightPopoverSurfaceCoordinator(
            viewModel: viewModel, router: router, cardPresenter: spy,
            hostViewProvider: { hostView }, isVoiceOverRunning: { false }
        )
        let tap = ReaderHighlightTapEvent(
            highlightID: id, sourceRect: CGRect(x: 20, y: 120, width: 140, height: 22)
        )

        await viewModel.handleTap(tap, chapter: "Ch. 1")
        router.present(try #require(viewModel.presented))
        coordinator.routePresentation(theme: .paper)
        #expect(spy.presentCalls.count == 1)

        // The router closes itself (Copy / Share / delete outcome).
        router.dismiss()
        coordinator.routePresentation(theme: .paper)
        #expect(viewModel.presented == nil)

        // The same highlight, same rect, tapped again: content must change.
        await viewModel.handleTap(tap, chapter: "Ch. 1")
        #expect(viewModel.presented?.id == id)
        router.present(try #require(viewModel.presented))
        coordinator.routePresentation(theme: .paper)
        #expect(router.content?.id == id)
        #expect(spy.presentCalls.count == 2)
    }
}
#endif
