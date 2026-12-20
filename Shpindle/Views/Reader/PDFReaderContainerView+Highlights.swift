// Purpose: Highlight action handling and note input sheet for
// PDFReaderContainerView. Pure code extraction — no logic changes.
//
// @coordinates-with: PDFReaderContainerView.swift, PDFAnnotationBridge.swift,
//   PDFHighlightRenderer.swift, HighlightCoordinator.swift, HighlightPersisting.swift

#if canImport(UIKit)
import SwiftUI
import SwiftData

extension PDFReaderContainerView {

    // MARK: - Selection menu

    /// Shows (or moves) the shared selection menu for a PDFKit selection.
    func requestSelectionMenu(for event: ReaderSelectionEvent) {
        let token = UUID()
        pendingSelectionEvent = event
        pdfSelectionToken = token
        SelectionPopoverRequest.post(
            selection: TextSelectionInfo(
                selectedText: event.selectedText,
                startUTF16: 0,
                endUTF16: event.selectedText.utf16.count
            ),
            requestToken: token,
            selectionRect: event.sourceRect
        )
    }

    func handleSelectionHighlightRequested(_ note: Notification) {
        guard isForCurrentSelection(note),
              let event = pendingSelectionEvent,
              let container = modelContainer else { return }
        handleHighlightAction(event: event, container: container, color: resolveHighlightColor(from: note))
        endSelection()
    }

    func handleSelectionNoteRequested(_ note: Notification) {
        guard isForCurrentSelection(note), pendingSelectionEvent != nil else { return }
        noteText = ""
        showNoteSheet = true
        // The sheet keeps `pendingSelectionEvent`; only PDFKit's selection goes.
        pdfSelectionToken = nil
        clearSelectionID += 1
    }

    /// Drops the menu's target and PDFKit's on-page selection.
    func endSelection() {
        pdfSelectionToken = nil
        clearSelectionID += 1
    }

    private func isForCurrentSelection(_ note: Notification) -> Bool {
        guard let token = pdfSelectionToken else { return false }
        return note.userInfo?["selectionRequestToken"] as? UUID == token
    }

    // MARK: - Highlight Actions

    /// Phase R4b: delegates to coordinator (persists -> renderer.apply() with real ID).
    ///
    func handleHighlightAction(
        event: ReaderSelectionEvent,
        container: ModelContainer,
        color: String
    ) {
        let locator = viewModel.makeLocator(for: event.anchor)

        if let coordinator = highlightCoordinator {
            Task {
                await coordinator.create(
                    locator: locator,
                    anchor: event.anchor,
                    selectedText: event.selectedText,
                    color: color
                )
            }
        } else {
            // Fallback: direct persistence + bridge-driven create if coordinator not ready
            let persistence = PersistenceActor(modelContainer: container)
            Task {
                try? await persistence.addHighlight(
                    locator: locator, anchor: event.anchor,
                    selectedText: event.selectedText, color: color,
                    note: nil, toBookWithKey: viewModel.bookFingerprintKey
                )
            }
            pendingHighlightPayload = PDFHighlightNotificationPayload(
                anchor: event.anchor, color: color
            )
            pendingHighlightId += 1
        }
        pendingSelectionEvent = nil
    }

    // MARK: - Note Input Sheet

    @ViewBuilder
    var pdfNoteInputSheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let event = pendingSelectionEvent {
                    Text(event.selectedText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                }
                PDFNoteTextEditor(text: $noteText)
            }
            .padding(.top)
            .noteKeyboardClearance()
            .navigationTitle("Add Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        showNoteSheet = false
                        pendingSelectionEvent = nil
                    }
                    .accessibilityIdentifier("pdfNoteCancelButton")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        guard let event = pendingSelectionEvent,
                              let container = modelContainer else {
                            showNoteSheet = false
                            return
                        }
                        handleHighlightWithNote(
                            event: event,
                            container: container,
                            note: Self.normalizedNote(noteText)
                        )
                        showNoteSheet = false
                    }
                    .disabled(Self.normalizedNote(noteText) == nil)
                    .accessibilityIdentifier("pdfNoteSaveButton")
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        // A swipe-down must not silently drop a typed note; Cancel still works.
        .interactiveDismissDisabled(Self.normalizedNote(noteText) != nil)
    }

    /// The note to store: trimmed, and nil when empty (a plain highlight).
    static func normalizedNote(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Phase R4b: delegates to coordinator for highlight with note.
    func handleHighlightWithNote(
        event: ReaderSelectionEvent,
        container: ModelContainer,
        note: String?
    ) {
        let locator = viewModel.makeLocator(for: event.anchor)
        let noteColor = LastHighlightColor.current()

        if let coordinator = highlightCoordinator {
            Task {
                await coordinator.create(
                    locator: locator,
                    anchor: event.anchor,
                    selectedText: event.selectedText,
                    color: noteColor,
                    note: note
                )
            }
        } else {
            let persistence = PersistenceActor(modelContainer: container)
            Task {
                try? await persistence.addHighlight(
                    locator: locator, anchor: event.anchor,
                    selectedText: event.selectedText, color: noteColor,
                    note: note, toBookWithKey: viewModel.bookFingerprintKey
                )
            }
            pendingHighlightPayload = PDFHighlightNotificationPayload(
                anchor: event.anchor, color: noteColor
            )
            pendingHighlightId += 1
        }
        pendingSelectionEvent = nil
    }
}
#endif

extension PDFReaderContainerView {
    /// Task 0164/0227: what the teammate renderer reads of your highlights: the drawn
    /// annotations (kept on top), the records (to fold your replies into a drawn
    /// root), and where to hide those replies; and a redraw when they change.
    @MainActor
    static func bindOwn(_ teammates: PDFTeammateAnnotationRenderer, to own: PDFHighlightRenderer) {
        teammates.ownAnnotations = { [own] in own.annotationMap.values.flatMap { $0 } }
        teammates.ownAnnotationsById = { [own] in own.annotationMap }
        teammates.ownRecords = { [own] in Array(own.records.values) }
        teammates.setOwnHidden = { [own] in own.setHidden($0) }
        // Your highlights drawn or redrawn later (the open's restore, an import, a
        // late arrival, a delete): fold replies into their roots again.
        own.onChange = { [weak teammates] in teammates?.refresh() }
    }
}

/// The PDF note sheet's field. Task 0240: it owns its focus state. Held by the reader
/// container (outside the sheet's presentation), the focus never reached the field, so the
/// keyboard waited for a tap instead of coming up with the sheet (task 0176's auto-focus).
private struct PDFNoteTextEditor: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $text)
            .frame(minHeight: 100, maxHeight: .infinity)
            .padding(.horizontal)
            .autoFocusNoteField($focused, editor: "pdfNote")
            .accessibilityIdentifier("pdfNoteTextEditor")
    }
}
