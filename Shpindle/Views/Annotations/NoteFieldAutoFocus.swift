// Purpose: Focus a note text field once its sheet/popover has finished presenting,
// so the keyboard comes up without a second tap (task 0176).
//
// Setting focus in `init`/immediately in `onAppear` races the presentation
// animation and the keyboard gets dropped, so focus is applied after a short
// settle delay. The `.task` is cancelled when the view goes away, so a sheet
// dismissed (or a highlight swapped) before the delay elapses never takes focus.

import SwiftUI

private struct NoteFieldAutoFocus: ViewModifier {
    var focus: FocusState<Bool>.Binding
    /// Task 0240: names the field in the focus telemetry line.
    let editor: String
    static let settleDelay: Duration = .milliseconds(350)

    func body(content: Content) -> some View {
        content
            .focused(focus)
            .onChange(of: focus.wrappedValue) { _, focused in
                NoteKeyboardTelemetry.noteFocus(focused, editor: editor)
            }
            .task {
                try? await Task.sleep(for: Self.settleDelay)
                guard !Task.isCancelled else { return }
                focus.wrappedValue = true
            }
    }
}

extension View {
    /// Focuses this field (raising the keyboard) shortly after it appears, and logs its
    /// focus changes as `editor` (task 0240).
    func autoFocusNoteField(_ focus: FocusState<Bool>.Binding, editor: String) -> some View {
        modifier(NoteFieldAutoFocus(focus: focus, editor: editor))
    }
}

// MARK: - Task 0241: the note box ends right above the keyboard

extension View {
    /// A note sheet's box fills the sheet down to the keyboard (a sheet's safe area already
    /// stops at the keyboard, so no overlap maths is needed) and keeps a small gap above it.
    func noteKeyboardClearance() -> some View { padding(.bottom, 8) }
}
